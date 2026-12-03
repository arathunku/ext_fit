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
end
