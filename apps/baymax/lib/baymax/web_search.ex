defmodule Baymax.WebSearch do
  @moduledoc false

  alias AgentCore.{BuiltinTools.ToolHelpers, Schema, Signal, Types}

  @search_url "https://api.tavily.com/search"
  @max_content_chars 800

  def format_response(json) when is_map(json) do
    answer =
      case Map.get(json, "answer") do
        value when is_binary(value) -> value
        _other -> nil
      end

    results =
      case Map.get(json, "results") do
        items when is_list(items) -> Enum.filter(items, &is_map/1)
        _other -> []
      end

    body =
      results
      |> Enum.with_index()
      |> Enum.map_join("\n\n", fn {item, index} ->
        format_result(index, item)
      end)

    text =
      case answer do
        answer when is_binary(answer) and answer != "" ->
          "Answer: " <> answer <> "\n\n" <> body

        _other ->
          body
      end

    if text == "", do: "(no results)", else: text
  end

  def format_response(_other), do: nil

  def create(api_key) do
    Types.make_tool(
      "web_search",
      "Search the web using the Tavily API. Returns an answer summary (when " <>
        "available) and the top results with title, URL, and a content snippet. " <>
        "Use this for current information beyond your training data.",
      Schema.obj(
        [
          {"query", Schema.str(description: "The search query")},
          {"max_results",
           Schema.int(
             description: "Maximum number of results to return (default 5)"
           )}
        ],
        required: ["query"]
      ),
      fn context ->
        if Signal.aborted?(context.signal) do
          Types.tool_text("Operation aborted", is_error: true)
        else
          query = ToolHelpers.string_arg(context.args, "query")

          max_results =
            context.args
            |> ToolHelpers.int_arg("max_results", 5)
            |> then(&min(10, max(1, &1)))

          run_search(api_key, query, max_results)
        end
      end,
      label: "Search the web"
    )
  end

  defp run_search(api_key, query, max_results) do
    payload = %{
      "query" => query,
      "max_results" => max_results,
      "include_answer" => true
    }

    result =
      Req.post(@search_url,
        headers: [
          {"authorization", "Bearer " <> api_key},
          {"content-type", "application/json"}
        ],
        body: Jason.encode!(payload),
        decode_body: false,
        redirect: false,
        retry: false
      )

    case result do
      {:ok, %Req.Response{status: status, body: body_text}}
      when status in 200..299 ->
        case Jason.decode(body_text) do
          {:ok, json} ->
            case format_response(json) do
              text when is_binary(text) ->
                Types.tool_text(text,
                  details: %{"query" => query, "result_status" => status}
                )

              nil ->
                Types.tool_text("Tavily returned an unexpected response format",
                  is_error: true
                )
            end

          {:error, %Jason.DecodeError{} = error} ->
            Types.tool_text(
              "Tavily returned invalid JSON: " <> Exception.message(error),
              is_error: true
            )
        end

      {:ok, %Req.Response{status: status, body: body_text}} ->
        Types.tool_text(
          "Tavily search failed with HTTP #{status}: #{String.trim(body_text)}",
          is_error: true
        )

      {:error, exception} ->
        Types.tool_text(Exception.message(exception), is_error: true)
    end
  rescue
    exception ->
      Types.tool_text(Exception.message(exception), is_error: true)
  end

  defp format_result(index, item) do
    title = string_field(item, "title") || "(untitled)"
    url = string_field(item, "url") || ""
    content = string_field(item, "content") || ""

    content =
      if String.length(content) > @max_content_chars do
        String.slice(content, 0, @max_content_chars) <> "..."
      else
        content
      end

    if content == "" do
      "#{index + 1}. #{title}\n   #{url}"
    else
      "#{index + 1}. #{title}\n   #{url}\n   #{content}"
    end
  end

  defp string_field(item, key) do
    case Map.get(item, key) do
      value when is_binary(value) -> value
      _other -> nil
    end
  end
end
