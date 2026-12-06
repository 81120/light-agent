defmodule Baymax.MixProject do
  use Mix.Project

  def project do
    [
      app: :baymax,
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
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:agent_core, in_umbrella: true},
      {:agent_llm, in_umbrella: true},
      {:agent_tui, in_umbrella: true},
      {:jason, "~> 1.4"},
      {:req, "~> 0.5"}
    ]
  end
end
