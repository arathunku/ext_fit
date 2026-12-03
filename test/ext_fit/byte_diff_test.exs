defmodule ExtFit.ByteDiffTest do
  use ExUnit.Case, async: true

  alias ExtFit.ByteDiff
  alias ExtFit.Record

  setup_all do
    %{input: input, records: records} = ExtFit.Fixtures.decoded!("Activity.fit")
    %{input: input, records: records}
  end

  test "equal binaries have no difference", %{input: input, records: records} do
    assert ByteDiff.first_difference(input, input, records) == nil
  end

  test "names the offset, the record covering it and a window of both sides", %{input: input, records: records} do
    index = Enum.find_index(records, &(is_map(&1.__chunk__) and &1.__chunk__.offset > 12))
    record = Enum.at(records, index)
    offset = record.__chunk__.offset + 1
    <<head::binary-size(^offset), byte, tail::binary>> = input
    actual = <<head::binary, Bitwise.bxor(byte, 0xFF), tail::binary>>

    message = ByteDiff.first_difference(input, actual, records)

    assert message =~ "first difference at byte offset #{offset}"
    assert message =~ "record #{index} (#{Record.name(record)})"
    assert message =~ "expected: #{window(input, offset)}"
    assert message =~ "actual:   #{window(actual, offset)}"
  end

  test "a window stops at the end of the shorter side", %{input: input, records: records} do
    size = byte_size(input)
    actual = binary_part(input, 0, size - 3)

    message = ByteDiff.first_difference(input, actual, records)

    assert message =~ "first difference at byte offset #{size - 3}"
    assert message =~ "actual:   (end of data)"
    assert message =~ "expected: #{window(input, size - 3)}"
  end

  test "a difference at offset 0 is in the header record", %{input: input, records: records} do
    <<byte, rest::binary>> = input
    actual = <<Bitwise.bxor(byte, 0xFF), rest::binary>>

    message = ByteDiff.first_difference(input, actual, records)

    assert message =~ "first difference at byte offset 0, record 0 (header)"
    assert message =~ "expected: #{window(input, 0)}"
    assert message =~ "actual:   #{window(actual, 0)}"
  end

  test "a difference at the last byte is in the trailing CRC record", %{input: input, records: records} do
    last = byte_size(input) - 1
    <<head::binary-size(^last), byte>> = input
    actual = <<head::binary, Bitwise.bxor(byte, 0xFF)>>

    message = ByteDiff.first_difference(input, actual, records)

    assert message =~ "first difference at byte offset #{last}, record #{length(records) - 1} (crc)"
    assert message =~ "expected: #{window(input, last)}"
    assert message =~ "actual:   #{window(actual, last)}"
  end

  test "a window stops at the end of the shorter side when the expected side is the prefix", %{
    input: input,
    records: records
  } do
    size = byte_size(input)
    actual = input <> <<1, 2>>

    message = ByteDiff.first_difference(input, actual, records)

    assert message =~ "first difference at byte offset #{size}, no record covers this offset"
    assert message =~ "expected: (end of data)"
    assert message =~ "actual:   01 02"
  end

  test "an offset no record covers has no record" do
    message = ByteDiff.first_difference(<<1, 2>>, <<1, 3>>, [])

    assert message =~ "first difference at byte offset 1"
    assert message =~ "no record covers this offset"
  end

  # An independent oracle: ByteDiff.window/2 is private, so the expected text is built here.
  defp window(binary, offset) do
    binary
    |> binary_part(offset, min(16, byte_size(binary) - offset))
    |> :binary.bin_to_list()
    |> Enum.map_join(" ", &(&1 |> Integer.to_string(16) |> String.pad_leading(2, "0")))
  end
end
