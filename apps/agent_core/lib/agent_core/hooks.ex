defmodule AgentCore.Hooks do
  @moduledoc false

  defmodule BeforeToolCallContext do
    @moduledoc false
    @enforce_keys [:assistant, :call, :args, :context]
    defstruct [:assistant, :call, :args, :context]
  end

  defmodule BeforeToolCallResult do
    @moduledoc false
    @enforce_keys [:block, :block_reason, :block_terminate]
    defstruct [:block, :block_reason, :block_terminate]
  end

  defmodule AfterToolCallContext do
    @moduledoc false
    @enforce_keys [:assistant, :call, :args, :result, :is_error, :context]
    defstruct [:assistant, :call, :args, :result, :is_error, :context]
  end

  defmodule ToolResultUpdate do
    @moduledoc false
    @enforce_keys [
      :content,
      :details,
      :structured_content,
      :is_error,
      :terminate
    ]
    defstruct [:content, :details, :structured_content, :is_error, :terminate]
  end

  defmodule TurnContext do
    @moduledoc false
    @enforce_keys [:message, :tool_results, :context, :new_messages]
    defstruct [:message, :tool_results, :context, :new_messages]
  end
end
