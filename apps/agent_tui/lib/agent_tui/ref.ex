defmodule AgentTui.Ref do
  def new(value) do
    ref = make_ref()
    AgentTui.Store.put(ref, value)
    ref
  end

  def get(ref) do
    AgentTui.Store.fetch!(ref)
  end

  def put(ref, value) do
    AgentTui.Store.put(ref, value)
  end

  def update(ref, fun) do
    AgentTui.Store.update(ref, fun)
  end
end
