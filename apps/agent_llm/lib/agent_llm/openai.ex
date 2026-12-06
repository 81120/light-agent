defmodule AgentLlm.OpenAI do
  @moduledoc false

  alias AgentCore.{Message, Signal, Tool}

  alias AgentCore.Message.{
    AssistantMessage,
    CustomMessage,
    SystemMessage,
    ToolCall,
    ToolResultMessage,
    Usage,
    UserMessage
  }

  alias AgentLlm.OpenAI.Stream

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

  def message_to_openai(%SystemMessage{content: content}) do
    %{"role" => "system", "content" => content}
  end

  def message_to_openai(%UserMessage{content: parts}) do
    %{"role" => "user", "content" => user_content(parts)}
  end

  def message_to_openai(%AssistantMessage{} = message) do
    text = Message.text(message)
    calls = Message.tool_calls(message.content)

    json = %{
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
    %{"role" => "user", "content" => Message.text(message)}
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

  def error_message(model, reason, message) do
    %AssistantMessage{
      content: [],
      api: model.api,
      provider: model.provider,
      model: model.model_id,
      usage: Usage.empty(),
      stop_reason: reason,
      error_message: message,
      timestamp: Message.now()
    }
  end

  defp missing_key_message do
    "Missing API key. Set API_KEY (or OPENAI_API_KEY) in the environment " <>
      "or .env file, or pass api_key to the provider."
  end

  defp build_payload(model, context, options) do
    json = %{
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
    into = fn
      {:data, data}, {req, resp} ->
        if Signal.aborted?(signal) do
          {:halt, {req, resp}}
        else
          body = feed_body(resp.body, model, data, emit)
          {:cont, {req, %{resp | body: body}}}
        end

      _other, acc ->
        {:cont, acc}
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
      {:ok, %Req.Response{status: status, body: body}}
      when status in 200..299 ->
        Stream.finish(body_stream(body, model), signal, emit)

      {:ok, %Req.Response{status: status, body: body}} ->
        message =
          error_message(
            model,
            :error,
            "HTTP #{status} from provider: #{String.trim(raw_body(body))}"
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

  defp feed_body(body, _model, data, emit) when is_map(body) do
    stream = Stream.chunk(body.stream, data, emit)
    %{body | stream: stream, raw: body.raw <> data}
  end

  defp feed_body(_other, model, data, emit) do
    feed_body(%{stream: Stream.new(model), raw: ""}, model, data, emit)
  end

  defp body_stream(body, _model) when is_map(body), do: body.stream
  defp body_stream(_other, model), do: Stream.new(model)

  defp raw_body(body) when is_map(body), do: body.raw
  defp raw_body(_other), do: ""

  defp parts_text(parts) do
    for({:text, text} <- parts, into: "", do: text)
  end

  defp user_content(parts) do
    if Enum.all?(parts, &match?({:text, _text}, &1)) do
      parts_text(parts)
    else
      Enum.map(parts, &part_to_openai/1)
    end
  end

  defp part_to_openai({:text, text}) do
    %{"type" => "text", "text" => text}
  end

  defp part_to_openai({:image, data, mime_type}) do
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
end
