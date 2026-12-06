defmodule AgentCore.BuiltinTools do
  @moduledoc false

  alias AgentCore.BuiltinTools.{Bash, ReadFile, WriteFile}

  def create(cwd \\ nil) do
    [ReadFile.create(cwd), WriteFile.create(cwd), Bash.create(cwd)]
  end
end
