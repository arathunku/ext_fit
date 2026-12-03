defmodule ExtFit.CRC do
  @moduledoc """
  The CRC-16 of the FIT protocol (reflected, polynomial `0xA001`, initial value 0), the same value the
  FIT SDK computes with its nibble table.
  """

  import Bitwise

  @table 0..255
         |> Enum.map(fn byte ->
           Enum.reduce(1..8, byte, fn _bit, acc ->
             if (acc &&& 1) == 1, do: bxor(acc >>> 1, 0xA001), else: acc >>> 1
           end)
         end)
         |> List.to_tuple()

  @doc """
  Computes the FIT CRC-16 of `data`.

  ## Examples

      iex> ExtFit.CRC.crc("123456789")
      0xBB3D

      iex> ExtFit.CRC.crc(["1234", ["5", "6789"]])
      0xBB3D

  """
  @spec crc(iodata()) :: 0..0xFFFF
  def crc(data), do: update(0, data)

  @doc """
  Continues the CRC-16 `crc` of the bytes read so far with `data`, so a stream of chunks can be
  checksummed without joining them. `crc(data)` is `update(0, data)`.

  ## Examples

      iex> 0 |> ExtFit.CRC.update("1234") |> ExtFit.CRC.update("56789")
      0xBB3D

  """
  @spec update(0..0xFFFF, iodata()) :: 0..0xFFFF
  def update(crc, data) do
    data |> IO.iodata_to_binary() |> update_bytes(crc)
  end

  defp update_bytes(<<>>, crc), do: crc

  defp update_bytes(<<byte, rest::binary>>, crc) do
    update_bytes(rest, bxor(elem(@table, bxor(crc, byte) &&& 0xFF), crc >>> 8))
  end
end
