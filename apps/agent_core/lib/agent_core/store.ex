defmodule AgentCore.Store do
  use GenServer

  @table :agent_core_state

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, nil}
  end

  def fetch!(key) do
    case :ets.lookup(@table, key) do
      [{^key, value}] -> value
      [] -> raise KeyError, key: key, term: @table
    end
  end

  def put(key, value) do
    :ets.insert(@table, {key, value})
    :ok
  end

  def update(key, fun) do
    put(key, fun.(fetch!(key)))
  end

  def delete(key) do
    :ets.delete(@table, key)
    :ok
  end
end
