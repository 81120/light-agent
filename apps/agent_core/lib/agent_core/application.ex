defmodule AgentCore.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Task.Supervisor, name: AgentCore.TaskSup}
    ]

    Supervisor.start_link(children, strategy: :one_for_one)
  end
end
