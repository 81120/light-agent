defmodule AgentTui.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = [AgentTui.Store]

    Supervisor.start_link(children,
      strategy: :one_for_one,
      name: AgentTui.Supervisor
    )
  end
end
