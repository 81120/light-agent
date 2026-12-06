defmodule AgentCore.Types do
  @moduledoc false

  alias AgentCore.Tool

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

  defmodule Model do
    @moduledoc false
    @enforce_keys [
      :model_id,
      :model_name,
      :provider,
      :api,
      :base_url,
      :context_window,
      :max_tokens
    ]

    defstruct [
      :model_id,
      :model_name,
      :provider,
      :api,
      :base_url,
      :context_window,
      :max_tokens
    ]

    def default do
      %__MODULE__{
        model_id: "unknown",
        model_name: "unknown",
        provider: "unknown",
        api: "unknown",
        base_url: "",
        context_window: 0,
        max_tokens: 0
      }
    end
  end

  defmodule StreamOptions do
    @moduledoc false
    defstruct api_key: nil,
              temperature: nil,
              max_tokens_override: nil,
              session_id: nil,
              signal: nil

    def default do
      %__MODULE__{}
    end
  end

  defmodule ToolResult do
    @moduledoc false
    @enforce_keys [
      :result_parts,
      :result_details,
      :structured_content,
      :result_is_error,
      :terminate
    ]

    defstruct [
      :result_parts,
      :result_details,
      :structured_content,
      :result_is_error,
      :terminate
    ]
  end

  defmodule ToolContext do
    @moduledoc false
    @enforce_keys [:tool_call_id, :args, :signal, :on_update]
    defstruct [:tool_call_id, :args, :signal, :on_update]
  end

  defmodule LlmContext do
    @moduledoc false
    @enforce_keys [:messages, :tools]
    defstruct [:messages, :tools]
  end

  defmodule BeforeToolCallContext do
    @moduledoc false
    @enforce_keys [:bt_assistant, :bt_call, :bt_args, :bt_context]
    defstruct [:bt_assistant, :bt_call, :bt_args, :bt_context]
  end

  defmodule BeforeToolCallResult do
    @moduledoc false
    @enforce_keys [:block, :block_reason, :block_terminate]
    defstruct [:block, :block_reason, :block_terminate]
  end

  defmodule AfterToolCallContext do
    @moduledoc false
    @enforce_keys [
      :at_assistant,
      :at_call,
      :at_args,
      :at_result,
      :at_is_error,
      :at_context
    ]
    defstruct [
      :at_assistant,
      :at_call,
      :at_args,
      :at_result,
      :at_is_error,
      :at_context
    ]
  end

  defmodule ToolResultUpdate do
    @moduledoc false
    @enforce_keys [
      :u_content,
      :u_details,
      :u_structured_content,
      :u_is_error,
      :u_terminate
    ]
    defstruct [
      :u_content,
      :u_details,
      :u_structured_content,
      :u_is_error,
      :u_terminate
    ]
  end

  defmodule TurnContext do
    @moduledoc false
    @enforce_keys [
      :turn_message,
      :turn_tool_results,
      :turn_context,
      :turn_new_messages
    ]
    defstruct [
      :turn_message,
      :turn_tool_results,
      :turn_context,
      :turn_new_messages
    ]
  end

  defmodule LoopConfig do
    @moduledoc false
    @enforce_keys [
      :model,
      :stream_fn,
      :stream_options,
      :convert_to_llm,
      :transform_context,
      :before_tool_call,
      :after_tool_call,
      :finish_turn,
      :get_steering_messages,
      :get_follow_up_messages,
      :tool_execution,
      :max_turns
    ]

    defstruct [
      :model,
      :stream_fn,
      :stream_options,
      :convert_to_llm,
      :transform_context,
      :before_tool_call,
      :after_tool_call,
      :finish_turn,
      :get_steering_messages,
      :get_follow_up_messages,
      :tool_execution,
      :max_turns
    ]
  end

  def now do
    System.os_time(:microsecond) / 1_000_000
  end

  def system(content, timestamp \\ now()) do
    %SystemMessage{content: content, timestamp: timestamp}
  end

  def user(text, timestamp \\ now()) do
    user_parts([{:text, %{text: text}}], timestamp)
  end

  def user_parts(parts, timestamp \\ now()) do
    %UserMessage{content: parts, timestamp: timestamp}
  end

  def assistant(content, opts \\ []) do
    %AssistantMessage{
      content: content,
      api: opts[:api] || "unknown",
      provider: opts[:provider] || "unknown",
      model: opts[:model] || "unknown",
      usage: opts[:usage] || Usage.empty(),
      stop_reason: opts[:stop_reason] || :stop,
      error_message: opts[:error_message],
      timestamp: opts[:timestamp] || now()
    }
  end

  def assistant_text(text, opts \\ []) do
    assistant([{:text, text}], opts)
  end

  def tool_result(tool_call_id, tool_name, content, opts \\ []) do
    %ToolResultMessage{
      tool_call_id: tool_call_id,
      tool_name: tool_name,
      content: content,
      details: opts[:details],
      is_error: opts[:is_error] || false,
      timestamp: opts[:timestamp] || now(),
      duration_ms: opts[:duration_ms]
    }
  end

  def custom(kind, payload, timestamp \\ now()) do
    %CustomMessage{kind: kind, payload: payload, timestamp: timestamp}
  end

  def message_role(%SystemMessage{}), do: "system"
  def message_role(%UserMessage{}), do: "user"
  def message_role(%AssistantMessage{}), do: "assistant"
  def message_role(%ToolResultMessage{}), do: "toolResult"
  def message_role(%CustomMessage{kind: kind}), do: kind

  def message_timestamp(%SystemMessage{timestamp: t}), do: t
  def message_timestamp(%UserMessage{timestamp: t}), do: t
  def message_timestamp(%AssistantMessage{timestamp: t}), do: t
  def message_timestamp(%ToolResultMessage{timestamp: t}), do: t
  def message_timestamp(%CustomMessage{timestamp: t}), do: t

  def tool_text(text, opts \\ []) do
    %ToolResult{
      result_parts: [{:text, %{text: text}}],
      result_details: opts[:details],
      structured_content: opts[:structured_content],
      result_is_error: opts[:is_error] || false,
      terminate: opts[:terminate] || false
    }
  end

  def tool_textf(format, args, opts \\ []) do
    tool_text(:io_lib.format(format, args) |> IO.iodata_to_binary(), opts)
  end

  def make_tool(name, description, parameters, execute, opts \\ []) do
    %Tool{
      name: name,
      label: opts[:label] || name,
      description: description,
      parameters: parameters,
      execute: execute,
      execution_mode: opts[:execution_mode]
    }
  end

  def assistant_text_of_content(content) do
    for {:text, t} <- content, into: "", do: t
  end

  def assistant_tool_calls(content) do
    for {:tool_call, %ToolCall{} = call} <- content, do: call
  end

  def message_text(%UserMessage{content: content}) do
    for {:text, %{text: t}} <- content, into: "", do: t
  end

  def message_text(%AssistantMessage{content: content}) do
    assistant_text_of_content(content)
  end

  def message_text(%ToolResultMessage{content: content}) do
    for {:text, %{text: t}} <- content, into: "", do: t
  end

  def message_text(%SystemMessage{content: content}), do: content

  def message_text(%CustomMessage{payload: payload}) do
    Jason.encode!(payload)
  end

  def default_convert_to_llm(messages) do
    Enum.reject(messages, &match?(%CustomMessage{}, &1))
  end
end
