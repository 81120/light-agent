defmodule AgentCore.Message do
  @moduledoc false

  defmodule ToolCall do
    @moduledoc false
    @enforce_keys [:call_id, :name, :arguments, :arguments_error]
    defstruct [:call_id, :name, :arguments, :arguments_error]
  end

  defmodule Usage do
    @moduledoc false
    @enforce_keys [
      :input_tokens,
      :output_tokens,
      :cache_read_tokens,
      :cache_write_tokens,
      :reasoning_tokens,
      :total_tokens,
      :cost_usd
    ]

    defstruct [
      :input_tokens,
      :output_tokens,
      :cache_read_tokens,
      :cache_write_tokens,
      :reasoning_tokens,
      :total_tokens,
      :cost_usd
    ]

    def empty do
      %__MODULE__{
        input_tokens: 0,
        output_tokens: 0,
        cache_read_tokens: 0,
        cache_write_tokens: 0,
        reasoning_tokens: nil,
        total_tokens: 0,
        cost_usd: 0.0
      }
    end
  end

  defmodule SystemMessage do
    @moduledoc false
    @enforce_keys [:content, :timestamp]
    defstruct [:content, :timestamp]
  end

  defmodule UserMessage do
    @moduledoc false
    @enforce_keys [:content, :timestamp]
    defstruct [:content, :timestamp]
  end

  defmodule AssistantMessage do
    @moduledoc false
    @enforce_keys [
      :content,
      :api,
      :provider,
      :model,
      :usage,
      :stop_reason,
      :error_message,
      :timestamp
    ]

    defstruct [
      :content,
      :api,
      :provider,
      :model,
      :usage,
      :stop_reason,
      :error_message,
      :timestamp
    ]
  end

  defmodule ToolResultMessage do
    @moduledoc false
    @enforce_keys [
      :tool_call_id,
      :tool_name,
      :content,
      :details,
      :is_error,
      :timestamp,
      :duration_ms
    ]

    defstruct [
      :tool_call_id,
      :tool_name,
      :content,
      :details,
      :is_error,
      :timestamp,
      :duration_ms
    ]
  end

  defmodule CustomMessage do
    @moduledoc false
    @enforce_keys [:kind, :payload, :timestamp]
    defstruct [:kind, :payload, :timestamp]
  end

  def now do
    System.os_time(:microsecond) / 1_000_000
  end

  def system(content, timestamp \\ now()) do
    %SystemMessage{content: content, timestamp: timestamp}
  end

  def user(text, timestamp \\ now()) do
    %UserMessage{content: [{:text, text}], timestamp: timestamp}
  end

  def user_parts(parts, timestamp \\ now()) do
    %UserMessage{content: parts, timestamp: timestamp}
  end

  def assistant_text(text, opts \\ []) do
    %AssistantMessage{
      content: [{:text, text}],
      api: opts[:api] || "unknown",
      provider: opts[:provider] || "unknown",
      model: opts[:model] || "unknown",
      usage: opts[:usage] || Usage.empty(),
      stop_reason: opts[:stop_reason] || :stop,
      error_message: opts[:error_message],
      timestamp: opts[:timestamp] || now()
    }
  end

  def custom(kind, payload, timestamp \\ now()) do
    %CustomMessage{kind: kind, payload: payload, timestamp: timestamp}
  end

  def role(%SystemMessage{}), do: "system"
  def role(%UserMessage{}), do: "user"
  def role(%AssistantMessage{}), do: "assistant"
  def role(%ToolResultMessage{}), do: "tool_result"
  def role(%CustomMessage{kind: kind}), do: kind

  def text(%SystemMessage{content: content}), do: content
  def text(%UserMessage{content: parts}), do: content_text(parts)
  def text(%AssistantMessage{content: content}), do: content_text(content)
  def text(%ToolResultMessage{content: content}), do: content_text(content)
  def text(%CustomMessage{payload: payload}), do: Jason.encode!(payload)

  def tool_calls(content) do
    for {:tool_call, %ToolCall{} = call} <- content, do: call
  end

  def default_convert_to_llm(messages) do
    Enum.reject(messages, &match?(%CustomMessage{}, &1))
  end

  defp content_text(content) do
    for {:text, text} <- content, into: "", do: text
  end
end
