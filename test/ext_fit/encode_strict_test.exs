defmodule ExtFit.EncodeStrictTest do
  # `field_bytes: :ignore` writes every field from its `:raw_value`. This pins which fields of which
  # fixtures that cannot reproduce, and why, in test/support/encode_manifest.exs.
  use ExUnit.Case, async: true

  alias ExtFit.Encode
  alias ExtFit.Encode.Value
  alias ExtFit.Record.FitData
  alias ExtFit.Types.DevFieldDefinition
  alias ExtFit.Types.FieldData
  alias ExtFit.Types.FieldDefinition

  @manifest_path __DIR__ |> Path.join("../support/encode_manifest.exs") |> Path.expand()
  @max_listed 20

  @header """
  # Which payloads `ExtFit.Encode.encode/2` with `field_bytes: :ignore` cannot reproduce from the
  # decoded `:raw_value`, per fixture and reason, pinned by test/ext_fit/encode_strict_test.exs.
  #
  #   * `:unknown_field` - a field the profile does not know: it has no `:raw_value`, so it is
  #     written as the invalid sentinel.
  #   * `:string_tail` - a string field with bytes other than NUL after its first NUL: the decoder
  #     reads a string up to the first NUL.
  #
  # Any new, changed or vanished entry fails the test. Regenerate with
  #
  #     EXT_FIT_REGEN_MANIFEST=1 mix test test/ext_fit/encode_strict_test.exs
  #
  # and review the diff of this file.
  """

  describe "field_bytes: :ignore on the fixtures" do
    test "diverges from the original bytes exactly as the manifest says" do
      fixtures = ExtFit.Fixtures.decoded()
      assert length(fixtures) > 10

      encode_errors =
        for %{name: name, records: records} <- fixtures,
            match?({:error, _reason}, Encode.encode(records, field_bytes: :ignore)),
            do: name

      assert encode_errors == []

      divergences = Enum.map(fixtures, &divergences/1)

      unexplained = for {_name, _counts, unexplained} <- divergences, entry <- unexplained, do: entry

      assert unexplained == [], unexplained_message(unexplained)

      actual =
        for {name, counts, _unexplained} <- divergences, counts != %{}, into: %{}, do: {name, counts}

      if System.get_env("EXT_FIT_REGEN_MANIFEST") do
        File.write!(@manifest_path, manifest_source(actual))
        flunk("manifest regenerated, review the diff of #{Path.relative_to_cwd(@manifest_path)}")
      end

      {expected, _binding} = Code.eval_file(@manifest_path)

      assert actual == expected, diff_message(expected, actual)
    end
  end

  # `{name, %{reason => count}, unexplained}` for one fixture. Every payload `Value.encode/3` does not
  # write back is classified from the original bytes and the definition, never from the encoder output.
  defp divergences(%{name: name, records: records}) do
    entries =
      for {%FitData{def_mesg: %{endian: endian}, fields: fields}, index} <- Enum.with_index(records),
          %{field_def: %type{} = field_def} = fd when type in [FieldDefinition, DevFieldDefinition] <- fields,
          encoded = Value.encode(fd.raw_value, field_def, endian),
          encoded != {:ok, fd.bytes} do
        case reason(fd) do
          nil -> {name, index, field_def.num, fd.bytes, encoded}
          reason -> reason
        end
      end

    {reasons, unexplained} = Enum.split_with(entries, &is_atom/1)
    {name, Enum.frequencies(reasons), unexplained}
  end

  defp reason(%FieldData{field_def: %{field: nil}}), do: :unknown_field
  defp reason(%FieldData{field_def: %{base_type: %{name: :string}}, bytes: bytes}), do: string_tail(bytes)
  defp reason(_field_data), do: nil

  defp string_tail(bytes) do
    case :binary.split(bytes, <<0>>) do
      [_text, tail] -> if String.replace(tail, <<0>>, "") != "", do: :string_tail
      [_text] -> nil
    end
  end

  defp unexplained_message(unexplained) do
    listed =
      unexplained
      |> Enum.take(@max_listed)
      |> Enum.map_join("\n", fn {name, index, num, bytes, encoded} ->
        "  #{name} record #{index} field #{num}: original #{inspect(bytes)}, encoded #{inspect(encoded)}"
      end)

    "#{length(unexplained)} payloads differ for no known reason (first #{@max_listed}):\n#{listed}"
  end

  defp diff_message(expected, actual) do
    differing =
      expected
      |> Map.keys()
      |> Kernel.++(Map.keys(actual))
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.reject(&(expected[&1] == actual[&1]))
      |> Enum.map_join("\n", fn name ->
        "  #{name}\n    expected: #{inspect(expected[name])}\n    actual:   #{inspect(actual[name])}"
      end)

    "the manifest in #{Path.relative_to_cwd(@manifest_path)} differs from the strict divergences " <>
      "(regenerate with EXT_FIT_REGEN_MANIFEST=1 and review the diff):\n#{differing}"
  end

  defp manifest_source(actual) do
    entries =
      actual
      |> Enum.sort()
      |> Enum.map_join(", ", fn {name, counts} ->
        "#{inspect(name)} => %{#{counts |> Enum.sort() |> Enum.map_join(", ", &count_source/1)}}"
      end)

    @header <> (("%{" <> entries <> "}") |> Code.format_string!() |> IO.iodata_to_binary()) <> "\n"
  end

  # The project formatter (Styler) writes integers of five digits or more with underscores.
  defp count_source({reason, count}) do
    digits = Integer.to_string(count)

    digits =
      if count >= 10_000,
        do: digits |> String.reverse() |> String.replace(~r/\d{3}(?=\d)/, "\\0_") |> String.reverse(),
        else: digits

    "#{reason}: #{digits}"
  end
end
