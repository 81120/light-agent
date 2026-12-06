defmodule AgentCore.BuiltinTools.WriteFile do
  @moduledoc false

  alias AgentCore.BuiltinTools.ToolHelpers
  alias AgentCore.{Schema, Types}

  def create(cwd \\ nil) do
    Types.make_tool(
      "write_file",
      "Create or overwrite a UTF-8 text file. Parent directories must exist.",
      Schema.obj(
        [
          {"path", Schema.str(description: "Path to the file")},
          {"content", Schema.str(description: "Full file contents")}
        ],
        required: ["path", "content"]
      ),
      fn context ->
        path = ToolHelpers.string_arg(context.args, "path")
        content = ToolHelpers.string_arg(context.args, "content")

        File.write!(ToolHelpers.resolve(cwd, path), content)

        Types.tool_text("Wrote #{byte_size(content)} bytes to #{path}",
          details: %{"path" => path, "bytes" => byte_size(content)}
        )
      end,
      label: "Write file"
    )
  end
end
