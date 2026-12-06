import Config

config :logger, :default_handler,
  filters: [
    drop_fd_steal:
      {fn %{msg: msg} = event, _extra ->
         if inspect(msg) =~ "driver_select", do: :stop, else: {:ok, event, nil}
       end, nil}
  ]
