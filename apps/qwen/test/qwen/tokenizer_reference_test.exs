defmodule Qwen.TokenizerReferenceTest do
  use ExUnit.Case, async: true

  alias Qwen.Tokenizer

  @repo "Qwen/Qwen3-Embedding-0.6B"
  @reference_path Path.join(__DIR__, "../tokenizer_reference.json")

  test "tokenizer reference and round-trip" do
    case Qwen.Hub.locate(@repo, ["tokenizer.json"]) do
      {:ok, dir} ->
        tok = Tokenizer.load(Path.join(dir, "tokenizer.json"))
        cases = @reference_path |> File.read!() |> Jason.decode!()

        {failed, roundtrip_failed} =
          Enum.reduce(cases, {0, 0}, fn {text, expected}, {failed, rt} ->
            actual = Tokenizer.encode(tok, text)

            failed =
              if actual != expected do
                IO.puts(
                  "MISMATCH #{inspect(text)}\n  expected: " <>
                    inspect(expected) <>
                    "\n  actual:   " <> inspect(actual)
                )

                failed + 1
              else
                failed
              end

            rt =
              if Tokenizer.decode(
                   tok,
                   Tokenizer.encode(tok, text, add_eos: false)
                 ) !=
                   Tokenizer.nfc(text) do
                rt + 1
              else
                rt
              end

            {failed, rt}
          end)

        assert failed == 0
        assert roundtrip_failed == 0

      {:error, :not_found} ->
        :ok
    end
  end
end
