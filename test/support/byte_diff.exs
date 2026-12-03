defmodule ExtFit.ByteDiff do
  @moduledoc false

  alias ExtFit.Chunk
  alias ExtFit.Record
  alias ExtFit.Record.FitCrc

  @window 16

  @doc """
  Describes the first byte at which `actual` differs from `expected`: its offset, the record of
  `records` whose chunk covers it (chunk offsets are absolute in `expected`) and a window of
  both sides starting there. `nil` when the binaries are equal.
  """
  @spec first_difference(binary(), binary(), [Record.t()]) :: nil | String.t()
  def first_difference(same, same, _records), do: nil

  def first_difference(expected, actual, records) do
    offset = :binary.longest_common_prefix([expected, actual])

    Enum.join(
      [
        "first difference at byte offset #{offset}, #{record_at(records, offset)}",
        "  expected: #{window(expected, offset)}",
        "  actual:   #{window(actual, offset)}"
      ],
      "\n"
    )
  end

  defp record_at(records, offset) do
    records
    |> Enum.with_index()
    |> Enum.find(fn {record, _index} -> covers?(record, offset) end)
    |> case do
      {record, index} -> "record #{index} (#{label(record)})"
      nil -> "no record covers this offset"
    end
  end

  # Record.name/1 calls a trailing FitCrc "header".
  defp label(%FitCrc{}), do: "crc"
  defp label(record), do: Record.name(record)

  defp covers?(%{__chunk__: %Chunk{offset: start, size: size}}, offset), do: offset in start..(start + size - 1)//1
  defp covers?(_record, _offset), do: false

  defp window(binary, offset) when offset >= byte_size(binary), do: "(end of data)"

  defp window(binary, offset) do
    binary
    |> binary_part(offset, min(@window, byte_size(binary) - offset))
    |> :binary.bin_to_list()
    |> Enum.map_join(" ", &(&1 |> Integer.to_string(16) |> String.pad_leading(2, "0")))
  end
end
