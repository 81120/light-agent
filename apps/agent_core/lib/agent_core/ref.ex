defmodule AgentCore.Ref do
  def new(value) do
    ref = make_ref()
    AgentCore.Store.put(ref, value)
    ref
  end

  def get(ref) do
    AgentCore.Store.fetch!(ref)
  end

  def put(ref, value) do
    AgentCore.Store.put(ref, value)
  end

  def update(ref, fun) do
    AgentCore.Store.update(ref, fun)
  end
end
