defmodule AgentTui.Env do
  @moduledoc false

  alias AgentTui.Component

  defstruct [:rows, :columns, components: %{}]

  @type t :: %__MODULE__{}

  @journal :agent_tui_env_updates

  def make(rows, columns, components) do
    %__MODULE__{rows: rows, columns: columns, components: components}
  end

  def component_state(%__MODULE__{} = env, %Component{id: id}) do
    case journal() do
      %{^id => {_module, state}} ->
        state

      _ ->
        case env.components do
          %{^id => {_module, state}} -> state
          _ -> nil
        end
    end
  end

  def has_component?(%__MODULE__{} = env, %Component{id: id}) do
    Map.has_key?(journal(), id) or Map.has_key?(env.components, id)
  end

  def update_component(%__MODULE__{} = env, %Component{} = component, fun) do
    journal_put(
      component.id,
      {component.module, fun.(component_state(env, component))}
    )

    :ok
  end

  def render_component(%__MODULE__{} = env, %Component{} = component, width) do
    state = component_state(env, component)
    {lines, state} = component.module.render(state, max(1, width), env)
    journal_put(component.id, {component.module, state})
    lines
  end

  def handle_input(%__MODULE__{} = env, %Component{} = component, data) do
    if function_exported?(component.module, :handle_input, 3) do
      update_component(
        env,
        component,
        &component.module.handle_input(&1, data, env)
      )
    end

    :ok
  end

  def set_focused(%__MODULE__{} = env, %Component{} = component, focused) do
    if function_exported?(component.module, :set_focused, 2) do
      update_component(
        env,
        component,
        &component.module.set_focused(&1, focused)
      )
    end

    :ok
  end

  def clear_updates, do: :erlang.erase(@journal)

  def take_updates do
    updates = journal()
    :erlang.erase(@journal)
    updates
  end

  defp journal do
    case :erlang.get(@journal) do
      :undefined -> %{}
      updates -> updates
    end
  end

  defp journal_put(id, entry),
    do: :erlang.put(@journal, Map.put(journal(), id, entry))
end
