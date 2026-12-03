defmodule ExtFit.DecodeCorruptionsTest do
  use ExUnit.Case, async: true

  alias ExtFit.Decode
  alias ExtFit.Encode
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Record.FitHeader

  @files ExtFit.Fixtures.dir()
  @small_limit 100_000
  @junk [<<0xFF, 1, 2, 3>>, <<5>>]
  @chained ~w(activity-settings.fit event_timestamp.fit garmin-fr935-cr.fit invalid/activity-activity-filecrc.fit)

  for path <- ExtFit.Fixtures.paths() do
    name = Path.relative_to(path, @files)

    test "#{name} keeps encode!(records) <> rest == input under corruption" do
      input = File.read!(unquote(path))

      failures =
        input
        |> corruptions()
        |> Enum.flat_map(fn {label, corrupted} -> check(label, corrupted) end)

      assert failures == []
    end

    if name in @chained do
      test "#{name} refuses a second sub-file without the .FIT type frame" do
        input = File.read!(unquote(path))
        {:ok, records} = Decode.decode(input)
        [_first, %FitHeader{__chunk__: %{offset: offset}} | _] = Enum.filter(records, &match?(%FitHeader{}, &1))

        corrupted =
          binary_part(input, 0, offset + 8) <>
            ".GIT" <> binary_part(input, offset + 12, byte_size(input) - offset - 12)

        assert {:error, "Invalid type frame: \".GIT\"", records, rest} = Decode.decode(corrupted)
        assert byte_size(rest) == byte_size(corrupted) - offset
        assert Encode.encode!(records) <> rest == corrupted
      end
    end
  end

  defp corruptions(input) do
    size = byte_size(input)
    <<header_size, _::binary>> = input

    inside = [100, 700, 1500]

    truncations =
      if size <= @small_limit do
        [1, 11, 13, header_size + 1, size - 3, size - 2, size - 1, div(size, 4), div(size, 2), div(size * 3, 4)] ++
          inside
      else
        [1, 11, 13, header_size + 1] ++ inside
      end

    truncated =
      truncations
      |> Enum.filter(&(&1 > 0 and &1 < size))
      |> Enum.uniq()
      |> Enum.map(&{"truncated at #{&1}", binary_part(input, 0, &1)})

    appended = if size <= @small_limit, do: Enum.map(@junk, &{"appended #{inspect(&1)}", input <> &1}), else: []

    truncated ++ appended ++ developer_definition_cut(input)
  end

  # Cuts the first developer data definition one byte into its developer field definitions, right after the
  # developer field count byte. A definition is 6 bytes (header, reserved, architecture, message number, field
  # count), 3 per field, then the developer field count byte.
  defp developer_definition_cut(input) do
    records =
      case Decode.decode(input) do
        {:ok, records} -> records
        {:error, _reason, records, _rest} -> records
      end

    case Enum.find(records, &match?(%FitDefinition{is_developer_data: true, dev_field_defs: [_ | _]}, &1)) do
      %FitDefinition{__chunk__: %{offset: offset}, field_defs: field_defs} ->
        cut = offset + 6 + 3 * length(field_defs) + 1 + 1
        [{"developer definition cut at #{cut}", binary_part(input, 0, cut)}]

      nil ->
        []
    end
  end

  # Returns the failures of one corrupted input: a raise, or a break of the encode! contract.
  defp check(label, corrupted) do
    case Decode.decode(corrupted) do
      {:ok, records} ->
        expect(label, Encode.encode!(records) == corrupted, "ok records do not encode to the input")

      {:error, _reason, records, rest} ->
        expect(label, Encode.encode!(records) <> rest == corrupted, "encode!(records) <> rest differs")
    end
  rescue
    error -> ["#{label}: raised #{Exception.format(:error, error, __STACKTRACE__)}"]
  end

  defp expect(_label, true, _message), do: []
  defp expect(label, false, message), do: ["#{label}: #{message}"]
end
