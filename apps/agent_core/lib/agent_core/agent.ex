defmodule AgentCore.Agent do
  @moduledoc false

  use GenServer

  alias AgentCore.{LlmContext, Loop, Message, Model, Signal, StreamOptions}
  alias AgentCore.Message.{AssistantMessage, SystemMessage}

  defmodule Queue do
    @moduledoc false
    defstruct [:items, :mode]
  end

  defmodule State do
    @moduledoc false

    defstruct [
      :model,
      :tools,
      :messages,
      :system_prompt,
      :streaming_message,
      :error_message,
      :convert_to_llm,
      :transform_context,
      :stream_fn,
      :get_api_key,
      :api_key,
      :temperature,
      :session_id,
      :before_tool_call,
      :after_tool_call,
      :finish_turn,
      :tool_execution,
      :max_turns,
      :steering,
      :follow_up,
      :active_signal,
      :run_ref,
      :last_result,
      listeners: [],
      next_listener_id: 0,
      is_streaming: false,
      waiters: []
    ]
  end

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))
  end

  def subscribe(agent, listener) do
    id = GenServer.call(agent, {:subscribe, listener})

    fn -> GenServer.cast(agent, {:unsubscribe, id}) end
  end

  def steer(agent, message),
    do: GenServer.call(agent, {:enqueue, :steering, message})

  def follow_up(agent, message),
    do: GenServer.call(agent, {:enqueue, :follow_up, message})

  def clear_steering_queue(agent),
    do: GenServer.call(agent, {:clear_queue, :steering})

  def clear_follow_up_queue(agent),
    do: GenServer.call(agent, {:clear_queue, :follow_up})

  def clear_all_queues(agent) do
    clear_steering_queue(agent)
    clear_follow_up_queue(agent)
  end

  def peek_queued_messages(agent),
    do: GenServer.call(agent, :peek_queued_messages)

  def set_steering_mode(agent, mode),
    do: GenServer.call(agent, {:set_queue_mode, :steering, mode})

  def set_follow_up_mode(agent, mode),
    do: GenServer.call(agent, {:set_queue_mode, :follow_up, mode})

  def abort(agent), do: GenServer.call(agent, :abort)

  def reset(agent), do: GenServer.call(agent, :reset)

  def messages(agent), do: GenServer.call(agent, :messages)
  def tools(agent), do: GenServer.call(agent, :tools)
  def streaming?(agent), do: GenServer.call(agent, :streaming?)
  def error(agent), do: GenServer.call(agent, :error)

  def prompt(agent, text), do: prompt_message(agent, Message.user(text))

  def prompt_message(agent, message), do: run(agent, [message])

  def prompt_sync(agent, text),
    do: prompt_message_sync(agent, Message.user(text))

  def prompt_message_sync(agent, message) do
    prompt_message(agent, message)
    await_run(agent)
  end

  def continue(agent), do: run_continue(agent)

  def continue_sync(agent) do
    continue(agent)
    await_run(agent)
  end

  @impl true
  def init(opts) do
    stream_fn = Keyword.fetch!(opts, :stream_fn)
    system_prompt = Keyword.get(opts, :system_prompt, "")
    messages = Keyword.get(opts, :messages, [])

    initial_messages =
      case messages do
        [%SystemMessage{} | _] ->
          messages

        _ when system_prompt != "" ->
          [Message.system(system_prompt) | messages]

        _ ->
          messages
      end

    {:ok,
     %State{
       model: Keyword.get(opts, :model, Model.default()),
       tools: Keyword.get(opts, :tools, []),
       messages: initial_messages,
       system_prompt: system_prompt,
       streaming_message: nil,
       error_message: nil,
       convert_to_llm:
         Keyword.get(opts, :convert_to_llm, &Message.default_convert_to_llm/1),
       transform_context: Keyword.get(opts, :transform_context),
       stream_fn: stream_fn,
       get_api_key: Keyword.get(opts, :get_api_key),
       api_key: Keyword.get(opts, :api_key),
       temperature: Keyword.get(opts, :temperature),
       session_id: Keyword.get(opts, :session_id),
       before_tool_call: Keyword.get(opts, :before_tool_call),
       after_tool_call: Keyword.get(opts, :after_tool_call),
       finish_turn: Keyword.get(opts, :finish_turn),
       tool_execution: Keyword.get(opts, :tool_execution, :parallel),
       max_turns: Keyword.get(opts, :max_turns, 100),
       steering: %Queue{
         items: [],
         mode: Keyword.get(opts, :steering_mode, :one_at_a_time)
       },
       follow_up: %Queue{
         items: [],
         mode: Keyword.get(opts, :follow_up_mode, :one_at_a_time)
       },
       active_signal: nil,
       run_ref: nil,
       last_result: nil
     }}
  end

  @impl true
  def handle_call({:subscribe, listener}, _from, state) do
    id = state.next_listener_id

    {:reply, id,
     %{
       state
       | next_listener_id: id + 1,
         listeners: state.listeners ++ [{id, listener}]
     }}
  end

  @impl true
  def handle_call({:enqueue, key, message}, _from, state) do
    queue = Map.fetch!(state, key)
    {:reply, :ok, %{state | key => %{queue | items: queue.items ++ [message]}}}
  end

  def handle_call({:clear_queue, key}, _from, state) do
    queue = Map.fetch!(state, key)
    {:reply, :ok, %{state | key => %{queue | items: []}}}
  end

  def handle_call({:set_queue_mode, key, mode}, _from, state) do
    queue = Map.fetch!(state, key)
    {:reply, :ok, %{state | key => %{queue | mode: mode}}}
  end

  def handle_call({:drain_queue, key}, _from, state) do
    {drained, state} = drain_state(state, key)
    {:reply, drained, state}
  end

  def handle_call(:peek_queued_messages, _from, state) do
    {:reply, queue_peek(state.steering) ++ queue_peek(state.follow_up), state}
  end

  def handle_call(:abort, _from, state) do
    if state.active_signal, do: Signal.abort(state.active_signal)
    {:reply, :ok, state}
  end

  def handle_call(:reset, _from, state) do
    messages =
      if state.system_prompt == "" do
        []
      else
        [Message.system(state.system_prompt)]
      end

    {:reply, :ok,
     %{
       state
       | messages: messages,
         streaming_message: nil,
         error_message: nil,
         steering: %{state.steering | items: []},
         follow_up: %{state.follow_up | items: []}
     }}
  end

  def handle_call(:messages, _from, state), do: {:reply, state.messages, state}
  def handle_call(:tools, _from, state), do: {:reply, state.tools, state}

  def handle_call(:streaming?, _from, state),
    do: {:reply, state.is_streaming, state}

  def handle_call(:error, _from, state),
    do: {:reply, state.error_message, state}

  def handle_call({:prompt, prompts}, _from, state) do
    if state.is_streaming do
      {:reply, {:error, "Agent is already streaming"}, state}
    else
      {:reply, :ok, spawn_run(state, prompts)}
    end
  end

  def handle_call(:continue, _from, state) do
    if state.is_streaming do
      {:reply, {:error, "Agent is already streaming"}, state}
    else
      case Enum.reverse(state.messages) do
        [] ->
          {:reply, {:error, "Cannot continue: no messages in context"}, state}

        [%AssistantMessage{} | _] ->
          key =
            if queue_peek(state.steering) != [], do: :steering, else: :follow_up

          {batch, state} = drain_state(state, key)

          if batch == [] do
            {:reply, {:error, "Cannot continue from an assistant message"},
             state}
          else
            {:reply, :ok, spawn_run(state, batch)}
          end

        _ ->
          {:reply, :ok, spawn_run(state, [])}
      end
    end
  end

  def handle_call(:await_run, _from, %{run_ref: nil} = state),
    do: {:reply, {:ok, state.last_result}, state}

  def handle_call(:await_run, from, state),
    do: {:noreply, %{state | waiters: [from | state.waiters]}}

  @impl true
  def handle_cast({:unsubscribe, id}, state) do
    {:noreply,
     %{state | listeners: Enum.reject(state.listeners, &match?({^id, _}, &1))}}
  end

  @impl true
  def handle_info({:loop_event, event}, state) do
    {:noreply, state |> apply_event(event) |> fan_out(event)}
  end

  def handle_info({:stream_event, event}, state) do
    case Loop.partial(event) do
      nil ->
        {:noreply, state}

      message ->
        case state.streaming_message do
          nil ->
            state = %{state | streaming_message: message}
            {:noreply, fan_out(state, {:message_start, message})}

          _partial ->
            state = %{state | streaming_message: message}
            {:noreply, fan_out(state, {:message_update, message, event})}
        end
    end
  end

  def handle_info({:run_finished, result}, state) do
    state = cleanup_run(state)

    {reply, state} =
      case result do
        {:ok, new_messages} ->
          {{:ok, new_messages}, %{state | last_result: new_messages}}

        {:raised, error, stacktrace} ->
          {{:raised, error, stacktrace},
           %{
             state
             | last_result: [],
               error_message: Exception.message(error)
           }}
      end

    state = reply_waiters(state, reply)
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{run_ref: ref} = state) do
    state = cleanup_run(state)

    state = %{
      state
      | error_message: "Agent run crashed: " <> Exception.format_exit(reason),
        last_result: []
    }

    state = reply_waiters(state, {:crashed, reason})
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp run(agent, prompts) do
    case GenServer.call(agent, {:prompt, prompts}) do
      :ok -> :ok
      {:error, message} -> raise ArgumentError, message
    end
  end

  defp run_continue(agent) do
    case GenServer.call(agent, :continue) do
      :ok -> :ok
      {:error, message} -> raise ArgumentError, message
    end
  end

  defp await_run(agent) do
    case GenServer.call(agent, :await_run, :infinity) do
      {:ok, result} ->
        result

      {:raised, error, stacktrace} ->
        reraise error, stacktrace

      {:crashed, reason} ->
        raise "Agent run crashed: " <> Exception.format_exit(reason)
    end
  end

  defp spawn_run(state, prompts) do
    agent = self()
    signal = Signal.create()

    max_tokens_override =
      if state.model.max_tokens > 0, do: state.model.max_tokens, else: nil

    stream_options = %StreamOptions{
      api_key: api_key(state),
      temperature: state.temperature,
      max_tokens_override: max_tokens_override,
      session_id: state.session_id,
      signal: signal
    }

    config = %Loop.Config{
      model: state.model,
      stream_fn: state.stream_fn,
      stream_options: stream_options,
      convert_to_llm: state.convert_to_llm,
      transform_context: state.transform_context,
      before_tool_call: state.before_tool_call,
      after_tool_call: state.after_tool_call,
      finish_turn: state.finish_turn,
      drain_steering: fn -> GenServer.call(agent, {:drain_queue, :steering}) end,
      drain_follow_up: fn ->
        GenServer.call(agent, {:drain_queue, :follow_up})
      end,
      tool_execution: state.tool_execution,
      max_turns: state.max_turns
    }

    context = %LlmContext{messages: state.messages, tools: state.tools}
    emit = fn event -> send(agent, {:loop_event, event}) end

    {:ok, pid} =
      Task.Supervisor.start_child(AgentCore.TaskSup, fn ->
        result =
          try do
            {:ok, Loop.run(config, agent, context, signal, emit, prompts)}
          rescue
            error -> {:raised, error, __STACKTRACE__}
          end

        send(agent, {:run_finished, result})
      end)

    ref = Process.monitor(pid)

    %{
      state
      | is_streaming: true,
        active_signal: signal,
        run_ref: ref
    }
  end

  defp api_key(state) do
    case state.get_api_key do
      nil -> state.api_key
      get -> get.(state.model.provider)
    end
  end

  defp apply_event(state, {:message_start, %AssistantMessage{} = message}) do
    %{state | streaming_message: message}
  end

  defp apply_event(
         state,
         {:message_update, %AssistantMessage{} = message, _event}
       ) do
    %{state | streaming_message: message}
  end

  defp apply_event(state, {:message_end, %AssistantMessage{} = message}) do
    error_message =
      case message.stop_reason do
        :aborted -> message.error_message || "Operation aborted"
        :error -> message.error_message || "Model request failed"
        _ -> state.error_message
      end

    %{
      state
      | streaming_message: nil,
        error_message: error_message,
        messages: state.messages ++ [message]
    }
  end

  defp apply_event(state, {:message_end, message}) do
    %{state | messages: state.messages ++ [message]}
  end

  defp apply_event(state, :agent_start), do: %{state | error_message: nil}
  defp apply_event(state, _event), do: state

  defp fan_out(state, event) do
    Enum.each(state.listeners, fn {_id, listener} ->
      deliver(listener, event)
    end)

    state
  end

  defp deliver(listener, event) when is_pid(listener),
    do: send(listener, {:agent_event, event})

  defp deliver(listener, event) when is_function(listener, 1),
    do: listener.(event)

  defp cleanup_run(state) do
    if state.run_ref, do: Process.demonitor(state.run_ref, [:flush])

    %{
      state
      | is_streaming: false,
        active_signal: nil,
        streaming_message: nil,
        run_ref: nil
    }
  end

  defp reply_waiters(state, reply) do
    Enum.each(state.waiters, &GenServer.reply(&1, reply))
    %{state | waiters: []}
  end

  defp drain_state(state, key) do
    queue = Map.fetch!(state, key)
    {drained, queue} = queue_drain(queue)
    {drained, %{state | key => queue}}
  end

  defp queue_peek(%Queue{items: items, mode: :all}), do: items
  defp queue_peek(%Queue{items: [], mode: :one_at_a_time}), do: []

  defp queue_peek(%Queue{items: [first | _], mode: :one_at_a_time}),
    do: [first]

  defp queue_drain(%Queue{} = queue) do
    drained = queue_peek(queue)
    {drained, %{queue | items: Enum.drop(queue.items, length(drained))}}
  end
end
