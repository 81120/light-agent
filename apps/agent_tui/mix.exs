defmodule AgentTui.MixProject do
  use Mix.Project

  def project do
    [
      app: :agent_tui,
      version: "0.1.0",
      elixir: "~> 1.15",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {AgentTui.Application, []}
    ]
  end

  defp deps do
    []
  end
end
