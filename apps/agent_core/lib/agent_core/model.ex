defmodule AgentCore.Model do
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

  defstruct @enforce_keys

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
