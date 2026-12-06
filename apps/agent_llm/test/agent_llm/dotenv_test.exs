defmodule AgentLlm.DotenvTest do
  use ExUnit.Case, async: true

  alias AgentLlm.Dotenv

  test "dotenv parsing" do
    content =
      [
        "# comment line",
        "API_KEY=abc123",
        "BASE_URL = https://example.com/v1/chat/completions ",
        "MODEL=\"glm-4.7-flash\"",
        "export TOKEN='quoted'",
        "EMPTY=",
        "not_a_pair"
      ]
      |> Enum.join("\n")

    values = Dotenv.parse(content)

    find = fn name -> List.keyfind(values, name, 0) end

    assert {"API_KEY", "abc123"} == find.("API_KEY")

    assert {"BASE_URL", "https://example.com/v1/chat/completions"} ==
             find.("BASE_URL")

    assert {"MODEL", "glm-4.7-flash"} == find.("MODEL")
    assert {"TOKEN", "quoted"} == find.("TOKEN")
    assert {"EMPTY", ""} == find.("EMPTY")
    assert nil == find.("not_a_pair")

    assert String.ends_with?(
             find.("BASE_URL") |> elem(1),
             "/chat/completions"
           )

    assert [] == Dotenv.load(path: "/nonexistent/.env")
  end
end
