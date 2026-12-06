defmodule Qwen.TokenizerTest do
  use ExUnit.Case, async: true

  alias Qwen.Tokenizer

  @tiny Tokenizer.make(
          [
            {"a", 0},
            {"b", 1},
            {"c", 2},
            {"ab", 3},
            {"Ġ", 4},
            {"Ġa", 5},
            {"H", 6},
            {"e", 7}
          ],
          [{"a", "b"}, {"Ġ", "a"}],
          [{"<|im_start|>", 100}, {"<|im_end|>", 101}],
          101
        )

  test "byte-level mapping" do
    assert Tokenizer.byte_level(" ") == "Ġ"
    assert Tokenizer.byte_level("\n") == "Ċ"
    assert Tokenizer.byte_level("ÿ") == "Ã¿"
    assert Tokenizer.byte_level("€") == "âĤ¬"
    assert Tokenizer.byte_level("’") == "âĢĻ"
  end

  test "pretokenize basics" do
    assert Tokenizer.pretokenize("Hello world") == ["Hello", " world"]
  end

  test "pretokenize spaces" do
    assert Tokenizer.pretokenize("Hello  world") == ["Hello", " ", " world"]
  end

  test "pretokenize leading spaces" do
    assert Tokenizer.pretokenize("  Hello") == [" ", " Hello"]
  end

  test "pretokenize contraction" do
    assert Tokenizer.pretokenize("don't") == ["don", "'t"]
  end

  test "pretokenize digits" do
    assert Tokenizer.pretokenize("12345") == ["1", "2", "3", "4", "5"]
  end

  test "pretokenize newlines" do
    assert Tokenizer.pretokenize("Hello\n\nworld") == ["Hello", "\n\n", "world"]
  end

  test "pretokenize mixed ws" do
    assert Tokenizer.pretokenize("Hello\n \nworld") == [
             "Hello",
             "\n \n",
             "world"
           ]
  end

  test "pretokenize ws before number" do
    assert Tokenizer.pretokenize("x 5") == ["x", " ", "5"]
  end

  test "pretokenize cjk" do
    assert Tokenizer.pretokenize("世界") == ["世界"]
  end

  test "bpe merges" do
    assert Tokenizer.encode(@tiny, "abc", add_eos: false) == [3, 2]
  end

  test "bpe space word" do
    assert Tokenizer.encode(@tiny, "a a", add_eos: false) == [0, 5]
  end

  test "special token split" do
    assert Tokenizer.encode(@tiny, "a<|im_start|>b", add_eos: false) == [
             0,
             100,
             1
           ]
  end

  test "eos appended" do
    assert Tokenizer.encode(@tiny, "a") == [0, 101]
  end

  test "eos truncated" do
    assert Tokenizer.encode(@tiny, "a", max_length: 1) == [0]
  end

  test "nfc composes" do
    precomposed = "é"
    assert Tokenizer.nfc(precomposed) == precomposed
  end

  test "nfc composes decomposed input" do
    assert Tokenizer.nfc("cafe" <> <<0xCC, 0x81>>) == "café"
  end

  test "roundtrip via decode on tiny" do
    ids = Tokenizer.encode(@tiny, "a<|im_end|>b", add_eos: false)
    assert ids == [0, 101, 1]
    assert Tokenizer.decode(@tiny, ids) == "a<|im_end|>b"
  end
end
