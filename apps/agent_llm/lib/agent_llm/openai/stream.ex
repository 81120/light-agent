defmodule AgentLlm.OpenAI.Stream do
  @moduledoc false

  alias AgentCore.{Message, Signal}
  alias AgentCore.Message.{AssistantMessage, ToolCall, Usage}
  alias AgentLlm.{OpenAI, Sse}

  defmodule Acc do
    @moduledoc false

    defstruct [
      :text,
      :thinking,
      :has_text,
      :has_thinking,
      :text_index,
      :tools,
      :finish_reason,
      :usage,
      :started
    ]
  end

  defmodule ToolAcc do
    @moduledoc false

    defstruct [:id, :index, :name, :args, :started]
  end

  defstruct [:model, :sse, :acc]

  def new(model) do
    %__MODULE__{model: model, sse: Sse.new(), acc: new_acc()}
  end

  def chunk(%__MODULE__{} = stream, data, emit) do
    {lines, sse} = Sse.feed(stream.sse, data)

    acc =
      Enum.reduce(lines, stream.acc, &handle_line(&2, &1, stream.model, emit))

    %{stream | sse: sse, acc: acc}
  end

  def finish(%__MODULE__{} = stream, signal, emit) do
    if Signal.aborted?(signal) do
      message =
        OpenAI.error_message(stream.model, :aborted, "Operation aborted")

      emit.({:assistant_error, :aborted, message})
      message
    else
      finish_stream(stream, emit)
    end
  end

  defp finish_stream(%__MODULE__{} = stream, emit) do
    model = stream.model
    acc = ensure_started(stream.acc, model, emit)

    if acc.has_thinking do
      emit.({:thinking_end, 0, acc.thinking, partial(acc, model)})
    end

    if acc.has_text do
      emit.({:text_end, acc.text_index, acc.text, partial(acc, model)})
    end

    Enum.each(ordered_tools(acc), fn tool ->
      {arguments, arguments_error} = OpenAI.parse_arguments(tool.args)

      call = %ToolCall{
        call_id: if(tool.id == "", do: "call_#{tool.index}", else: tool.id),
        name: tool.name,
        arguments: arguments,
        arguments_error: arguments_error
      }

      emit.({:toolcall_end, tool.index, call, partial(acc, model)})
    end)

    reason =
      case acc.finish_reason do
        reason when reason in ["tool_calls", "function_call"] -> :tool_use
        "length" -> :length
        "content_filter" -> :error
        _other -> if(map_size(acc.tools) == 0, do: :stop, else: :tool_use)
      end

    final = %AssistantMessage{
      content: partial_content(acc),
      api: model.api,
      provider: model.provider,
      model: model.model_id,
      usage: acc.usage,
      stop_reason: reason,
      error_message:
        if(reason == :error,
          do: "Response was blocked by the provider's content filter",
          else: nil
        ),
      timestamp: Message.now()
    }

    emit.({:assistant_done, reason, final})
    final
  end

  defp handle_line(acc, line, model, emit) do
    line = String.trim(line)

    if String.starts_with?(line, "data:") do
      payload =
        line
        |> String.replace_prefix("data:", "")
        |> String.trim()

      if payload == "[DONE]" do
        acc
      else
        case Jason.decode(payload) do
          {:ok, json} when is_map(json) -> handle_chunk(acc, json, model, emit)
          _other -> acc
        end
      end
    else
      acc
    end
  end

  defp handle_chunk(acc, json, model, emit) do
    acc =
      case Map.get(json, "usage") do
        nil -> acc
        usage -> %{acc | usage: OpenAI.usage_of_json(usage)}
      end

    case Map.get(json, "choices") do
      [choice | _rest] when is_map(choice) ->
        acc = handle_choice(acc, choice, model, emit)

        case Map.get(choice, "finish_reason") do
          reason when is_binary(reason) -> %{acc | finish_reason: reason}
          _other -> acc
        end

      _other ->
        acc
    end
  end

  defp handle_choice(acc, choice, model, emit) do
    case Map.get(choice, "delta") do
      delta when is_map(delta) ->
        acc = ensure_started(acc, model, emit)

        acc =
          case Map.get(delta, "reasoning_content") do
            content when is_binary(content) and content != "" ->
              add_thinking(acc, content, model, emit)

            _other ->
              acc
          end

        acc =
          case Map.get(delta, "content") do
            content when is_binary(content) and content != "" ->
              add_text(acc, content, model, emit)

            _other ->
              acc
          end

        case Map.get(delta, "tool_calls") do
          calls when is_list(calls) ->
            Enum.reduce(calls, acc, &handle_tool_delta(&2, &1, model, emit))

          _other ->
            acc
        end

      _other ->
        acc
    end
  end

  defp handle_tool_delta(acc, json, model, emit) do
    index =
      case Map.get(json, "index") do
        value when is_integer(value) -> value
        _other -> 0
      end

    tool =
      case Map.get(acc.tools, index) do
        nil ->
          %ToolAcc{id: "", index: index, name: "", args: "", started: false}

        tool ->
          tool
      end

    tool =
      case Map.get(json, "id") do
        id when is_binary(id) -> %{tool | id: id}
        _other -> tool
      end

    {tool, delta} =
      case Map.get(json, "function") do
        function when is_map(function) ->
          tool =
            case Map.get(function, "name") do
              name when is_binary(name) and name != "" -> %{tool | name: name}
              _other -> tool
            end

          delta =
            case Map.get(function, "arguments") do
              args when is_binary(args) -> args
              _other -> nil
            end

          {tool, delta}

        _other ->
          {tool, nil}
      end

    acc =
      if tool.started do
        %{acc | tools: Map.put(acc.tools, index, tool)}
      else
        tool = %{tool | started: true}
        acc = %{acc | tools: Map.put(acc.tools, index, tool)}
        acc = ensure_started(acc, model, emit)
        emit.({:toolcall_start, index, partial(acc, model)})
        acc
      end

    case delta do
      nil ->
        acc

      delta ->
        tool = Map.get(acc.tools, index)
        tool = %{tool | args: tool.args <> delta}
        acc = %{acc | tools: Map.put(acc.tools, index, tool)}
        emit.({:toolcall_delta, index, delta, partial(acc, model)})
        acc
    end
  end

  defp add_text(acc, delta, model, emit) do
    acc = ensure_started(acc, model, emit)

    if acc.has_text do
      acc = %{acc | text: acc.text <> delta}
      emit.({:text_delta, acc.text_index, delta, partial(acc, model)})
      acc
    else
      text_index = if acc.has_thinking, do: 1, else: 0
      acc = %{acc | has_text: true, text_index: text_index}
      emit.({:text_start, text_index, partial(acc, model)})
      acc = %{acc | text: acc.text <> delta}
      emit.({:text_delta, text_index, delta, partial(acc, model)})
      acc
    end
  end

  defp add_thinking(acc, delta, model, emit) do
    acc = ensure_started(acc, model, emit)

    if acc.has_thinking do
      acc = %{acc | thinking: acc.thinking <> delta}
      emit.({:thinking_delta, 0, delta, partial(acc, model)})
      acc
    else
      acc = %{acc | has_thinking: true}
      emit.({:thinking_start, 0, partial(acc, model)})
      acc = %{acc | thinking: acc.thinking <> delta}
      emit.({:thinking_delta, 0, delta, partial(acc, model)})
      acc
    end
  end

  defp new_acc do
    %Acc{
      text: "",
      thinking: "",
      has_text: false,
      has_thinking: false,
      text_index: 0,
      tools: %{},
      finish_reason: nil,
      usage: Usage.empty(),
      started: false
    }
  end

  defp ensure_started(acc, model, emit) do
    if acc.started do
      acc
    else
      emit.({:assistant_start, partial(%{acc | started: true}, model)})
      %{acc | started: true}
    end
  end

  defp partial(acc, model) do
    %AssistantMessage{
      content: partial_content(acc),
      api: model.api,
      provider: model.provider,
      model: model.model_id,
      usage: acc.usage,
      stop_reason: :pending,
      error_message: nil,
      timestamp: Message.now()
    }
  end

  defp partial_content(acc) do
    blocks =
      if acc.has_thinking do
        [{:thinking, acc.thinking, nil}]
      else
        []
      end

    blocks =
      if acc.has_text do
        blocks ++ [{:text, acc.text}]
      else
        blocks
      end

    tool_blocks =
      Enum.map(ordered_tools(acc), fn tool ->
        {arguments, arguments_error} = OpenAI.parse_arguments(tool.args)

        {:tool_call,
         %ToolCall{
           call_id: if(tool.id == "", do: "call_#{tool.index}", else: tool.id),
           name: tool.name,
           arguments: arguments,
           arguments_error: arguments_error
         }}
      end)

    blocks ++ tool_blocks
  end

  defp ordered_tools(acc) do
    acc.tools
    |> Enum.sort_by(fn {index, _tool} -> index end)
    |> Enum.map(fn {_index, tool} -> tool end)
  end
end
