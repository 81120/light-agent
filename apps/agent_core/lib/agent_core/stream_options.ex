defmodule AgentCore.StreamOptions do
  @moduledoc false

  defstruct api_key: nil,
            temperature: nil,
            max_tokens_override: nil,
            session_id: nil,
            signal: nil
end
