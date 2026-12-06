defmodule Baymax.Config do
  @moduledoc false

  alias AgentLlm.{Dotenv, OpenAI}
  alias AgentCore.Types.Model

  def get_config(names) do
    env = Dotenv.load()

    Enum.find_value(names, fn name ->
      System.get_env(name) || dotenv_value(env, name)
    end)
  end

  defp dotenv_value(env, name) do
    case List.keyfind(env, name, 0) do
      {_name, value} -> value
      nil -> nil
    end
  end

  def make_provider do
    model_id = get_config(["MODEL", "PI_MODEL"]) || "gpt-4.1-mini"

    base_url =
      get_config(["BASE_URL", "OPENAI_BASE_URL"]) || "https://api.openai.com/v1"

    model = %Model{
      model_id: model_id,
      model_name: model_id,
      provider: "openai",
      api: "openai",
      base_url: base_url,
      context_window: 128_000,
      max_tokens: 8192
    }

    {model,
     OpenAI.create(
       base_url: model.base_url,
       api_key: get_config(["API_KEY", "OPENAI_API_KEY"])
     )}
  end
end
