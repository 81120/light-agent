defmodule Baymax.WebSearchTest do
  use ExUnit.Case, async: true

  alias Baymax.WebSearch

  test "tavily response formatting" do
    response = %{
      "query" => "ocaml",
      "answer" => "OCaml is a functional programming language.",
      "results" => [
        %{
          "title" => "OCaml.org",
          "url" => "https://ocaml.org",
          "content" => "The official OCaml website."
        },
        %{
          "title" => "Reference manual",
          "url" => "https://v2.ocaml.org/manual/",
          "content" => "The OCaml reference manual."
        }
      ]
    }

    text = WebSearch.format_response(response)

    assert String.contains?(
             text,
             "Answer: OCaml is a functional programming language."
           )

    assert String.contains?(text, "1. OCaml.org")
    assert String.contains?(text, "https://ocaml.org")
    assert String.contains?(text, "2. Reference manual")

    assert WebSearch.format_response("oops") == nil

    assert WebSearch.format_response(%{"results" => []}) == "(no results)"

    long = String.duplicate("x", 2000)

    truncated =
      WebSearch.format_response(%{
        "results" => [%{"title" => "t", "url" => "u", "content" => long}]
      })

    assert String.contains?(truncated, "...")
  end

  test "create registers tool" do
    tool = WebSearch.create("tvly-test")
    assert tool.name == "web_search"
  end
end
