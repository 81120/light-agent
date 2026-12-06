defmodule AgentTui.Component do
  alias AgentTui.Env

  defstruct [:id, :module, :tui]

  @type t :: %__MODULE__{}

  @callback init(keyword()) :: map()
  @callback render(map(), pos_integer(), Env.t()) :: {[String.t()], map()}
  @callback handle_input(map(), binary(), Env.t()) :: map()
  @callback set_focused(map(), boolean()) :: map()
  @callback invalidate(map()) :: map()
  @callback handle_event(map(), term(), Env.t()) :: map()
  @callback tick(map()) :: map()

  @optional_callbacks init: 1,
                      render: 3,
                      handle_input: 3,
                      set_focused: 2,
                      invalidate: 1,
                      handle_event: 3,
                      tick: 1

  def update(%__MODULE__{tui: tui, id: id}, fun) when is_function(fun, 1) do
    GenServer.cast(tui, {:update_component, id, fun})
    :ok
  end

  def state(%__MODULE__{tui: tui} = component) do
    if is_pid(tui) and tui == self() do
      raise ArgumentError,
            "Component.state/1 called from the TUI process; " <>
              "read the state from the render env instead"
    end

    GenServer.call(tui, {:component_state, component.id})
  end

  def render(%__MODULE__{tui: tui} = component, width),
    do: AgentTui.Tui.render_component(tui, component, width)

  def handle_input(%__MODULE__{tui: tui} = component, data),
    do: AgentTui.Tui.handle_input(tui, component, data)

  def invalidate(%__MODULE__{module: module} = component) do
    if function_exported?(module, :invalidate, 1) do
      update(component, &module.invalidate/1)
    else
      :ok
    end
  end

  def start_interval(%__MODULE__{tui: tui, id: id}, interval_ms)
      when is_integer(interval_ms) and interval_ms > 0 do
    send(tui, {:start_interval, id, interval_ms})
    :ok
  end

  def stop_interval(%__MODULE__{tui: tui, id: id}) do
    send(tui, {:stop_interval, id})
    :ok
  end
end
