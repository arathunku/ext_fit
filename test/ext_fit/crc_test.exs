defmodule ExtFit.CRCTest do
  use ExUnit.Case, async: true

  alias ExtFit.CRC

  doctest CRC

  @files __DIR__ |> Path.join("../support/files") |> Path.expand()

  test "reproduces the stored header CRC of every fixture with a 14-byte header" do
    checked =
      for path <- ExtFit.Fixtures.paths(),
          <<14, _::binary-size(11), crc::16-little, _::binary>> = data <- [File.read!(path)],
          crc != 0 do
        assert CRC.crc(binary_part(data, 0, 12)) == crc, "header CRC mismatch in #{Path.relative_to(path, @files)}"
      end

    assert checked != []
  end

  describe "update/2" do
    test "feeding a binary in any two parts gives the CRC of the whole" do
      data = "123456789"

      for split <- 0..byte_size(data) do
        <<first::binary-size(^split), second::binary>> = data
        assert CRC.update(CRC.update(0, first), second) == CRC.crc(data), "split at #{split}"
      end
    end

    test "feeding a fixture in chunks of any size gives the CRC of the whole file" do
      data = ExtFit.Fixtures.paths() |> Enum.min_by(&File.stat!(&1).size) |> File.read!()

      for chunk_size <- [1, 2, 3, 7, 12, 14, 255, 4096, byte_size(data)] do
        chunked =
          data
          |> chunks(chunk_size)
          |> Enum.reduce(0, &CRC.update(&2, &1))

        assert chunked == CRC.crc(data), "chunks of #{chunk_size} bytes"
      end
    end

    test "takes iodata" do
      assert CRC.update(CRC.update(0, ["12", ["34"]]), [?5, "6789"]) == CRC.crc("123456789")
    end
  end

  defp chunks(<<>>, _size), do: []

  defp chunks(data, size) do
    take = min(size, byte_size(data))
    <<chunk::binary-size(^take), rest::binary>> = data
    [chunk | chunks(rest, size)]
  end
end
