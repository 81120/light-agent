defmodule AgentCore.BuiltinTools.Bash do
  @moduledoc false

  alias AgentCore.BuiltinTools.ToolHelpers
  alias AgentCore.{Schema, Types}

  @max_output 50_000

  def create(cwd \\ nil) do
    Types.make_tool(
      "bash",
      "Run a command with sh -c and return combined stdout/stderr. Commands run in the " <>
        "agent's working directory.",
      Schema.obj(
        [{"command", Schema.str(description: "Shell command to execute")}],
        required: ["command"]
      ),
      fn context ->
        command = ToolHelpers.string_arg(context.args, "command")
        run(command, cwd)
      end,
      label: "Run shell command"
    )
  end

  defp run(command, cwd) do
    out_path = tmp_path()
    err_path = tmp_path()
    marker = "pi_status_#{System.unique_integer([:positive])}"

    script =
      "exec >#{shell_quote(out_path)} 2>#{shell_quote(err_path)} < /dev/null\n" <>
        command <> "\nprintf '#{marker}%d' $?\n"

    {_output, status} = System.cmd("sh", ["-c", script], cmd_opts(cwd))

    out = File.read!(out_path)
    err = File.read!(err_path)
    File.rm!(out_path)
    File.rm!(err_path)

    {exit_code, out} = classify(status, out, marker)

    output =
      cond do
        err == "" -> out
        out == "" -> err
        true -> out <> "\n" <> err
      end

    output =
      if byte_size(output) > @max_output do
        binary_part(output, 0, @max_output) <>
          "\n[output truncated at 50000 characters]"
      else
        output
      end

    cond do
      exit_code == :signaled ->
        Types.tool_text(
          "Command was killed by signal #{status - 128}\n#{output}",
          is_error: true
        )

      exit_code == 0 ->
        Types.tool_text(
          if(output == "", do: "(no output)", else: output),
          details: %{"exit_code" => 0, "command" => command}
        )

      true ->
        Types.tool_text(
          "Command exited with code #{exit_code}\n#{output}",
          details: %{"exit_code" => exit_code, "command" => command},
          is_error: true
        )
    end
  end

  defp classify(status, out, marker) do
    case :binary.match(out, marker) do
      {pos, _len} ->
        code =
          out
          |> binary_part(
            pos + byte_size(marker),
            byte_size(out) - pos - byte_size(marker)
          )
          |> String.to_integer()

        {code, binary_part(out, 0, pos)}

      :nomatch when status >= 128 ->
        {:signaled, out}

      :nomatch ->
        {status, out}
    end
  end

  defp cmd_opts(nil), do: []
  defp cmd_opts(cwd), do: [cd: cwd]

  defp tmp_path do
    Path.join(
      System.tmp_dir!(),
      "pi_bash_#{System.unique_integer([:positive])}"
    )
  end

  defp shell_quote(path), do: "'" <> String.replace(path, "'", "'\\''") <> "'"
end
