defmodule AgentLlm.OpenAI do
  @moduledoc false

  alias AgentCore.{Ref, Signal, Tool, Types}

  alias AgentCore.Types.{
    AssistantMessage,
    CustomMessage,
    SystemMessage,
    ToolCall,
    ToolResultMessage,
    Usage,
    UserMessage
  }

  defmodule Acc do
    @moduledoc false
    defstruct [
      :text,
      :thinking,
      :has_text,
      :has_thinking,
      :text_index,
      :thinking_index,
      :tools,
      :finish_reason,
      :usage,
      :started
    ]
  end

  defmodule ToolAcc do
    @moduledoc false
    defstruct [:t_id, :t_index, :t_name, :t_args, :t_started]
  end

  def create(opts \\ []) do
    base_url = Keyword.get(opts, :base_url, "https://api.openai.com/v1")
    api_key = Keyword.get(opts, :api_key, System.get_env("OPENAI_API_KEY"))

    fn model, context, options, emit ->
      key = options.api_key || api_key

      cond do
        is_nil(key) ->
          message = error_message(model, :error, missing_key_message())
          emit.({:assistant_error, :error, message})
          message

        not is_nil(options.signal) and Signal.aborted?(options.signal) ->
          message = error_message(model, :aborted, "Operation aborted")
          emit.({:assistant_error, :aborted, message})
          message

        true ->
          base = if model.base_url == "", do: base_url, else: model.base_url
          url = chat_completions_url(base)
          payload = build_payload(model, context, options)
          signal = options.signal || Signal.create()
          stream_http(model, url, key, payload, signal, emit)
      end
    end
  end

  def stream_response(model, lines, signal, emit) do
    lines
    |> read_lines(new_acc(), model, signal, emit)
    |> finish(model, signal, emit)
  end

  def message_to_openai(%SystemMessage{content: content}) do
    %{"role" => "system", "content" => content}
  end

  def message_to_openai(%UserMessage{content: parts}) do
    %{"role" => "user", "content" => user_content(parts)}
  end

  def message_to_openai(%AssistantMessage{} = message) do
    text = Types.assistant_text_of_content(message.content)
    calls = Types.assistant_tool_calls(message.content)

    json =
      %{
        "role" => "assistant",
        "content" => if(text == "", do: nil, else: text)
      }

    if calls == [] do
      json
    else
      Map.put(json, "tool_calls", Enum.map(calls, &tool_call_to_openai/1))
    end
  end

  def message_to_openai(%ToolResultMessage{} = message) do
    %{
      "role" => "tool",
      "tool_call_id" => message.tool_call_id,
      "content" => parts_text(message.content)
    }
  end

  def message_to_openai(%CustomMessage{} = message) do
    %{"role" => "user", "content" => Types.message_text(message)}
  end

  def tool_call_to_openai(%ToolCall{} = call) do
    %{
      "id" => call.call_id,
      "type" => "function",
      "function" => %{
        "name" => call.name,
        "arguments" => Jason.encode!(call.arguments)
      }
    }
  end

  def tool_to_openai(%Tool{} = tool) do
    %{
      "type" => "function",
      "function" => %{
        "name" => tool.name,
        "description" => tool.description,
        "parameters" => tool.parameters
      }
    }
  end

  def usage_of_json(json) when is_map(json) do
    input = json_int(json, "prompt_tokens")
    output = json_int(json, "completion_tokens")

    total =
      case json_int(json, "total_tokens") do
        0 -> input + output
        total -> total
      end

    cache_read =
      case Map.get(json, "prompt_tokens_details") do
        details when is_map(details) -> json_int(details, "cached_tokens")
        _other -> 0
      end

    reasoning =
      case Map.get(json, "completion_tokens_details") do
        details when is_map(details) ->
          case Map.get(details, "reasoning_tokens") do
            value when is_integer(value) -> value
            _other -> nil
          end

        _other ->
          nil
      end

    %Usage{
      Usage.empty()
      | input_tokens: input,
        output_tokens: output,
        cache_read_tokens: cache_read,
        reasoning_tokens: reasoning,
        total_tokens: total
    }
  end

  def usage_of_json(_other), do: Usage.empty()

  def chat_completions_url(base) do
    base = String.replace_trailing(base, "/", "")

    if String.ends_with?(base, "/chat/completions") do
      base
    else
      base <> "/chat/completions"
    end
  end

  def parse_arguments(text) do
    if text == "" do
      {%{}, nil}
    else
      case Jason.decode(text) do
        {:ok, json} when is_map(json) ->
          {json, nil}

        {:ok, _other} ->
          {%{}, "tool arguments were not a JSON object"}

        {:error, error} ->
          {%{}, "invalid tool arguments JSON: " <> Exception.message(error)}
      end
    end
  end

  defp missing_key_message do
    "Missing API key. Set API_KEY (or OPENAI_API_KEY) in the environment " <>
      "or .env file, or pass ~api_key to the provider."
  end

  defp build_payload(model, context, options) do
    json =
      %{
        "model" => model.model_id,
        "messages" => Enum.map(context.messages, &message_to_openai/1),
        "stream" => true,
        "stream_options" => %{"include_usage" => true}
      }

    json =
      if context.tools == [] do
        json
      else
        Map.put(json, "tools", Enum.map(context.tools, &tool_to_openai/1))
      end

    json =
      case options.temperature do
        nil -> json
        temperature -> Map.put(json, "temperature", temperature)
      end

    case options.max_tokens_override do
      nil -> json
      tokens -> Map.put(json, "max_tokens", tokens)
    end
  end

  defp stream_http(model, url, key, payload, signal, emit) do
    acc = Ref.new(new_acc())
    remainder = Ref.new("")
    raw = Ref.new("")

    into = fn chunk, {req, resp} ->
      case chunk do
        {:data, data} ->
          if Signal.aborted?(signal) do
            {:halt, {req, resp}}
          else
            Ref.update(raw, &(&1 <> data))
            feed_data(acc, remainder, data, model, emit)
            {:cont, {req, resp}}
          end

        _other ->
          {:cont, {req, resp}}
      end
    end

    result =
      Req.post(url,
        headers: [
          {"authorization", "Bearer " <> key},
          {"content-type", "application/json"},
          {"accept", "text/event-stream"}
        ],
        body: Jason.encode!(payload),
        into: into,
        redirect: false,
        retry: false
      )

    case result do
      {:ok, %Req.Response{status: status}} when status in 200..299 ->
        finish(Ref.get(acc), model, signal, emit)

      {:ok, %Req.Response{status: status}} ->
        message =
          error_message(
            model,
            :error,
            "HTTP #{status} from provider: #{String.trim(Ref.get(raw))}"
          )

        emit.({:assistant_error, :error, message})
        message

      {:error, exception} ->
        raise exception
    end
  rescue
    exception ->
      reason = if Signal.aborted?(signal), do: :aborted, else: :error
      message = error_message(model, reason, Exception.message(exception))
      emit.({:assistant_error, reason, message})
      message
  end

  defp feed_data(acc, remainder, data, model, emit) do
    buffer = Ref.get(remainder) <> data
    parts = String.split(buffer, "\n")
    {lines, [rest]} = Enum.split(parts, -1)
    Ref.put(remainder, rest)

    Enum.each(lines, fn line ->
      Ref.update(acc, &handle_line(&1, line, model, emit))
    end)
  end

  defp read_lines(lines, acc, model, signal, emit) do
    if Signal.aborted?(signal) do
      acc
    else
      case lines do
        [] ->
          acc

        [line | rest] ->
          read_lines(
            rest,
            handle_line(acc, line, model, emit),
            model,
            signal,
            emit
          )
      end
    end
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
        usage -> %{acc | usage: usage_of_json(usage)}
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
          %ToolAcc{
            t_id: "",
            t_index: index,
            t_name: "",
            t_args: "",
            t_started: false
          }

        tool ->
          tool
      end

    tool =
      case Map.get(json, "id") do
        id when is_binary(id) -> %{tool | t_id: id}
        _other -> tool
      end

    {tool, delta} =
      case Map.get(json, "function") do
        function when is_map(function) ->
          tool =
            case Map.get(function, "name") do
              name when is_binary(name) and name != "" -> %{tool | t_name: name}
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
      if tool.t_started do
        %{acc | tools: Map.put(acc.tools, index, tool)}
      else
        tool = %{tool | t_started: true}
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
        tool = %{tool | t_args: tool.t_args <> delta}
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
      acc = %{acc | has_thinking: true, thinking_index: 0}
      emit.({:thinking_start, 0, partial(acc, model)})
      acc = %{acc | thinking: acc.thinking <> delta}
      emit.({:thinking_delta, 0, delta, partial(acc, model)})
      acc
    end
  end

  defp finish(acc, model, signal, emit) do
    if Signal.aborted?(signal) do
      message = error_message(model, :aborted, "Operation aborted")
      emit.({:assistant_error, :aborted, message})
      message
    else
      acc = ensure_started(acc, model, emit)

      if acc.has_thinking do
        emit.(
          {:thinking_end, acc.thinking_index, acc.thinking, partial(acc, model)}
        )
      end

      if acc.has_text do
        emit.({:text_end, acc.text_index, acc.text, partial(acc, model)})
      end

      ordered_tools = Enum.sort_by(acc.tools, fn {index, _tool} -> index end)

      Enum.each(ordered_tools, fn {_index, tool} ->
        {arguments, arguments_error} = parse_arguments(tool.t_args)

        call = %ToolCall{
          call_id:
            if(tool.t_id == "", do: "call_#{tool.t_index}", else: tool.t_id),
          name: tool.t_name,
          arguments: arguments,
          arguments_error: arguments_error
        }

        emit.({:toolcall_end, tool.t_index, call, partial(acc, model)})
      end)

      reason =
        case acc.finish_reason do
          reason when reason in ["tool_calls", "function_call"] -> :tool_use
          "length" -> :length
          "content_filter" -> :error
          _other -> if(ordered_tools == [], do: :stop, else: :tool_use)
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
        timestamp: Types.now()
      }

      emit.({:assistant_done, reason, final})
      final
    end
  end

  defp new_acc do
    %Acc{
      text: "",
      thinking: "",
      has_text: false,
      has_thinking: false,
      text_index: 0,
      thinking_index: 0,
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
      timestamp: Types.now()
    }
  end

  defp partial_content(acc) do
    blocks =
      if acc.has_thinking do
        [{:thinking, %{thinking: acc.thinking, signature: nil}}]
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
      acc.tools
      |> Enum.sort_by(fn {index, _tool} -> index end)
      |> Enum.map(fn {_index, tool} ->
        {arguments, arguments_error} =
          if tool.t_started do
            parse_arguments(tool.t_args)
          else
            {%{}, nil}
          end

        {:tool_call,
         %ToolCall{
           call_id:
             if(tool.t_id == "", do: "call_#{tool.t_index}", else: tool.t_id),
           name: tool.t_name,
           arguments: arguments,
           arguments_error: arguments_error
         }}
      end)

    blocks ++ tool_blocks
  end

  defp parts_text(parts) do
    for {:text, %{text: text}} <- parts, into: "", do: text
  end

  defp user_content(parts) do
    if Enum.all?(parts, &match?({:text, _part}, &1)) do
      parts_text(parts)
    else
      Enum.map(parts, &part_to_openai/1)
    end
  end

  defp part_to_openai({:text, %{text: text}}) do
    %{"type" => "text", "text" => text}
  end

  defp part_to_openai({:image, %{data: data, mime_type: mime_type}}) do
    %{
      "type" => "image_url",
      "image_url" => %{"url" => "data:" <> mime_type <> ";base64," <> data}
    }
  end

  defp json_int(json, key) do
    case Map.get(json, key) do
      value when is_integer(value) -> value
      _other -> 0
    end
  end

  defp error_message(model, reason, message) do
    %AssistantMessage{
      content: [],
      api: model.api,
      provider: model.provider,
      model: model.model_id,
      usage: Usage.empty(),
      stop_reason: reason,
      error_message: message,
      timestamp: Types.now()
    }
  end
end
