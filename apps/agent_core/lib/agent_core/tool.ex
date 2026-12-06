defmodule AgentCore.Tool do
  @moduledoc false

  defmodule Result do
    @moduledoc false
    @enforce_keys [:parts, :details, :structured_content, :is_error, :terminate]
    defstruct [:parts, :details, :structured_content, :is_error, :terminate]
  end

  defmodule Context do
    @moduledoc false
    @enforce_keys [:tool_call_id, :args, :signal, :on_update]
    defstruct [:tool_call_id, :args, :signal, :on_update]
  end

  @enforce_keys [
    :name,
    :label,
    :description,
    :parameters,
    :execute,
    :execution_mode
  ]
  defstruct [
    :name,
    :label,
    :description,
    :parameters,
    :execute,
    :execution_mode
  ]

  def build(name, description, parameters, execute, opts \\ []) do
    %__MODULE__{
      name: name,
      label: opts[:label] || name,
      description: description,
      parameters: parameters,
      execute: execute,
      execution_mode: opts[:execution_mode]
    }
  end

  def text(text, opts \\ []) do
    %Result{
      parts: [{:text, text}],
      details: opts[:details],
      structured_content: opts[:structured_content],
      is_error: opts[:is_error] || false,
      terminate: opts[:terminate] || false
    }
  end
end
