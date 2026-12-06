defmodule Pi.MixProject do
  use Mix.Project

  def project do
    [
      app: :pi,
      version: "0.1.0",
      elixir: "~> 1.15",
      apps_path: "apps",
      start_permanent: Mix.env() == :prod,
      deps: [],
      aliases: aliases()
    ]
  end

  defp aliases do
    [
      baymax: "run -e Baymax.App.run()"
    ]
  end
end
