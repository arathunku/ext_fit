defmodule ExtFit.DecodeComponentTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias ExtFit.Decode

  @bit_mask [1, 2, 4, 8, 16, 32, 64, 128]

  # The bit-by-bit algorithm `Decode.extract_component/3` replaced, kept as the reference.
  defp reference(input, bits, offset) do
    skipped_bytes = div(offset, 8)

    if skipped_bytes >= byte_size(input) do
      :invalid
    else
      <<_skipped::binary-size(^skipped_bytes)-unit(8), bytes::binary>> = input

      0..(bits - 1)
      |> Enum.reduce({0, bytes}, fn pos, {acc, bytes} ->
        nbit = rem(offset + pos, 8)

        case bytes do
          <<byte::8, rest::binary>> ->
            acc = acc ||| ((byte &&& Enum.at(@bit_mask, nbit)) >>> nbit) <<< pos
            if nbit == 7, do: {acc, rest}, else: {acc, bytes}

          _ ->
            {acc, nil}
        end
      end)
      |> elem(0)
    end
  end

  defp inputs do
    uniform = for byte <- [0xFF, 0x00, 0xAA, 0x55, 0x01, 0x80], length <- 0..9, do: :binary.copy(<<byte>>, length)
    ascending = for length <- 0..9, do: for(i <- 1..length//1, into: <<>>, do: <<i * 37 &&& 0xFF>>)
    mixed = [<<0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x23, 0x45, 0x67, 0x89>>, <<0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00>>]

    uniform ++ ascending ++ mixed
  end

  describe "extract_component/3" do
    test "matches the bit-by-bit reference for every offset and width" do
      for input <- inputs(), offset <- 0..63, bits <- 1..64 do
        assert Decode.extract_component(input, bits, offset) == reference(input, bits, offset),
               "input=#{inspect(input)} bits=#{bits} offset=#{offset}"
      end
    end

    test "is :invalid when the offset starts past the last byte" do
      assert Decode.extract_component(<<>>, 1, 0) == :invalid
      assert Decode.extract_component(<<0xFF>>, 1, 8) == :invalid
      assert Decode.extract_component(<<0xFF, 0xFF>>, 4, 16) == :invalid
    end

    test "reads bits past the end of the input as 0" do
      assert Decode.extract_component(<<0xFF>>, 16, 0) == 0xFF
      assert Decode.extract_component(<<0xFF>>, 8, 4) == 0x0F
      assert Decode.extract_component(<<0x00, 0xFF>>, 12, 12) == 0x0F
    end

    test "reads little-endian across byte boundaries" do
      assert Decode.extract_component(<<0xB4, 0x2D>>, 8, 4) == 0xDB
      assert Decode.extract_component(<<0x01, 0x02, 0x03, 0x04>>, 32, 0) == 0x04030201
    end

    test "rejects a width that is not positive" do
      assert_raise FunctionClauseError, fn -> Decode.extract_component(<<0xFF>>, 0, 0) end
      assert_raise FunctionClauseError, fn -> Decode.extract_component(<<0xFF>>, -1, 0) end
    end
  end
end
