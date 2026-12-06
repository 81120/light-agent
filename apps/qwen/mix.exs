defmodule Qwen.MixProject do
  use Mix.Project

  def project do
    [
      app: :qwen,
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
      extra_applications: [:logger, :crypto, :inets, :ssl]
    ]
  end

  defp deps do
    [
      {:emily, "~> 1.4"},
      {:jason, "~> 1.4"},
      {:req, "~> 0.5"}
    ]
  end
end
