defmodule AgentCore.BuiltinTools.ReadFile do
  @moduledoc false

  alias AgentCore.BuiltinTools.ToolHelpers
  alias AgentCore.{Schema, Types}

  def create(cwd \\ nil) do
    Types.make_tool(
      "read_file",
      "Read a UTF-8 text file. Returns at most 2000 lines by default. Use offset " <>
        "and limit to page through larger files.",
      Schema.obj(
        [
          {"path", Schema.str(description: "Path to the file")},
          {"offset",
           Schema.int(
             description:
               "1-based line number to start reading from (default 1)"
           )},
          {"limit",
           Schema.int(
             description: "Maximum number of lines to return (default 2000)"
           )}
        ],
        required: ["path"]
      ),
      fn context ->
        path = ToolHelpers.string_arg(context.args, "path")

        content = File.read!(ToolHelpers.resolve(cwd, path))

        lines = String.split(content, "\n")
        total = length(lines)
        offset = max(1, ToolHelpers.int_arg(context.args, "offset", 1))
        limit = max(1, ToolHelpers.int_arg(context.args, "limit", 2000))

        shown =
          lines
          |> Enum.drop(offset - 1)
          |> Enum.take(limit)
          |> Enum.join("\n")

        last = min(total, offset - 1 + limit)

        text =
          if offset > 1 or last < total do
            "#{shown}\n\n[showing lines #{offset}-#{last} of #{total}]"
          else
            shown
          end

        Types.tool_text(text,
          details: %{
            "path" => path,
            "total_lines" => total,
            "offset" => offset,
            "limit" => limit
          }
        )
      end,
      label: "Read file"
    )
  end
end
