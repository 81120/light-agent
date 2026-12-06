defmodule AgentTui.Component do
  alias AgentTui.Ref

  defstruct [:ref, :module]

  defmodule ChildLines do
    @enforce_keys [:cl_width, :cl_children, :cl_parts, :cl_lines]
    defstruct [:cl_width, :cl_children, :cl_parts, :cl_lines]
  end

  defmodule ContainerState do
    defstruct children: [], child_lines: nil
  end

  alias ChildLines
  alias ContainerState

  @type t :: %__MODULE__{ref: reference(), module: module()}

  def new(module, state) do
    %__MODULE__{ref: Ref.new(state), module: module}
  end

  def state(%__MODULE__{ref: ref}) do
    Ref.get(ref)
  end

  def render(%__MODULE__{module: module} = component, width) do
    module.render(component, width)
  end

  def handle_input(%__MODULE__{module: module} = component, input) do
    if function_exported?(module, :handle_input, 2) do
      module.handle_input(component, input)
    else
      :ok
    end
  end

  def set_focused(%__MODULE__{module: module} = component, focused) do
    if function_exported?(module, :set_focused, 2) do
      module.set_focused(component, focused)
    else
      :ok
    end
  end

  def invalidate(%__MODULE__{module: module} = component) do
    if function_exported?(module, :invalidate, 1) do
      module.invalidate(component)
    else
      :ok
    end
  end

  def same_lines?(a, b) do
    a == b
  end

  def render_child_lines(children, width, previous) do
    parts = Enum.map(children, &render(&1, width))

    unchanged =
      case previous do
        %ChildLines{
          cl_width: ^width,
          cl_children: prev_children,
          cl_parts: prev_parts
        } ->
          length(prev_children) == length(children) and
            children
            |> Enum.zip(prev_children)
            |> Enum.zip(parts)
            |> Enum.zip(prev_parts)
            |> Enum.all?(fn {{{child, prev_child}, part}, prev_part} ->
              child == prev_child and part == prev_part
            end)

        _ ->
          false
      end

    if unchanged do
      previous
    else
      %ChildLines{
        cl_width: width,
        cl_children: children,
        cl_parts: parts,
        cl_lines: List.flatten(parts)
      }
    end
  end

  def container_new do
    new(AgentTui.Container, %ContainerState{})
  end

  def add_child(%__MODULE__{} = container, %__MODULE__{} = child) do
    Ref.update(container.ref, fn %{children: children} = state ->
      %{state | children: children ++ [child]}
    end)
  end

  def remove_child(%__MODULE__{} = container, %__MODULE__{} = child) do
    Ref.update(container.ref, fn %ContainerState{children: children} = state ->
      %{state | children: Enum.reject(children, &(&1 == child))}
    end)
  end

  def clear(%__MODULE__{} = container) do
    Ref.update(container.ref, fn state -> %{state | children: []} end)
  end

  def children(%__MODULE__{} = container) do
    state(container).children
  end

  def invalidate_children(%__MODULE__{} = container) do
    Enum.each(children(container), &invalidate/1)
  end

  def container_render(%__MODULE__{} = container, width) do
    state = state(container)
    child_lines = render_child_lines(state.children, width, state.child_lines)
    Ref.put(container.ref, %{state | child_lines: child_lines})
    child_lines.cl_lines
  end
end

defmodule AgentTui.Container do
  alias AgentTui.Component

  def render(component, width) do
    Component.container_render(component, width)
  end

  def invalidate(component) do
    Component.invalidate_children(component)
  end
end
