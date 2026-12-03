defmodule ExtFit.ProfileTest do
  # An oracle for scripts/gen-profile: Garmin's profile CSVs are parsed here on their own, without the
  # generator's code, and compared with the generated ExtFit.Profile.Types and ExtFit.Profile.Messages.
  # A regeneration (an SDK bump or a generator change) that drifts from the CSVs fails here.
  use ExUnit.Case, async: true

  alias ExtFit.Profile.Messages
  alias ExtFit.Profile.Types

  @sdks Path.expand("../../sdks", __DIR__)
  @version @sdks |> Path.join("VERSION") |> File.read!() |> String.trim()
  @profile_dir Path.join(@sdks, "profile-#{@version}")

  setup_all do
    csv_types = csv_types()

    %{csv_types: csv_types, csv_messages: csv_message_entries(csv_types)}
  end

  test "types match Profile-Types.csv and the types scripts/gen-profile adds", %{csv_types: csv_types} do
    expected = type_entries(expected_types(csv_types))

    assert differences(expected, type_entries(generated_types(Types.types()))) == []
  end

  test "messages match Profile-Messages.csv", %{csv_messages: csv_messages} do
    assert differences(csv_messages, message_entries(Messages.messages())) == []
  end

  test "field_by_num/2 returns the very field of the message for every message and field" do
    for {_, msg} <- Messages.messages(), {_, field} <- msg.fields do
      assert Messages.field_by_num(msg.num, field.num) === field
    end
  end

  test "field_by_num/2 finds the target of every component" do
    for {_, msg} <- Messages.messages(),
        {_, field} <- msg.fields,
        component <- field.components ++ Enum.flat_map(field.subfields, & &1.components) do
      assert %{num: num} = Messages.field_by_num(msg.num, component.num)
      assert num == component.num
    end
  end

  # ExtFit.Decode.stream/2 skips messages it doesn't yield and reads only their timestamp field (253) to
  # keep the compressed timestamp clock right. A field that wrote the clock through components would be missed.
  test "no field 253 has components, and no component targets field 253" do
    fields = for {_, msg} <- Messages.messages(), {_, field} <- msg.fields, do: {msg, field}

    for {_msg, field} <- fields, field.num == 253 do
      assert field.components == []
      assert Enum.flat_map(field.subfields, & &1.components) == []
    end

    for {_msg, field} <- fields,
        component <- field.components ++ Enum.flat_map(field.subfields, & &1.components) do
      refute component.num == 253
    end
  end

  test "field_by_num/2 returns nil for an unknown message or field" do
    assert Messages.field_by_num(65_000, 0) == nil
    assert Messages.field_by_num(Messages.by_name(:record).num, 250) == nil
  end

  test "the generated modules are for the SDK version in sdks/VERSION" do
    for module <- [Types, Messages] do
      {:docs_v1, _anno, _language, _format, %{"en" => moduledoc}, _metadata, _docs} = Code.fetch_docs(module)

      assert moduledoc =~ "for profile from version: #{@version}"
    end
  end

  test "a generated profile that drifts from the CSVs is reported", %{
    csv_types: csv_types,
    csv_messages: csv_messages
  } do
    types = put_in(Types.types(), [:file, Access.key!(:values), 4, Access.key!(:name)], "drifted")

    messages =
      Messages.messages()
      |> update_in([:file_id, Access.key!(:fields), :product, Access.key!(:subfields)], &Enum.reverse/1)
      |> update_in([:record, Access.key!(:fields), :speed, Access.key!(:scale)], &(&1 * 10))

    type_differences = differences(type_entries(expected_types(csv_types)), type_entries(generated_types(types)))

    assert Enum.map(type_differences, &elem(&1, 0)) == [{"file", 4}]

    assert Enum.map(differences(csv_messages, message_entries(messages)), &elem(&1, 0)) == [
             {"file_id", "product"},
             {"record", "speed"}
           ]
  end

  # scripts/gen-profile puts its own types into the types map (Map.put), replacing a Profile-Types.csv
  # type of the same name.
  defp expected_types(csv_types) do
    generator_types = generator_types()
    names = Enum.map(generator_types, &elem(&1, 0))

    Enum.reject(csv_types, &(elem(&1, 0) in names)) ++ generator_types
  end

  defp generator_types do
    [major, minor, patch] = @version |> String.split(".") |> Enum.map(&String.to_integer/1)

    [
      {"bool", "enum", [{0, false}, {1, true}]},
      {"common_fields", "enum", [{250, "part_index"}, {253, "timestamp"}, {254, "message_index"}]},
      {"version", "uint16", [{major, "major"}, {minor, "minor"}, {patch, "patch"}]}
    ]
  end

  # A type row names the type and its base type, the value rows below it hold one value each.
  defp csv_types do
    "Profile-Types.csv"
    |> csv_rows()
    |> Enum.reduce([], fn
      [name, base_type, "", "" | _comment], types ->
        [{name, base_type, []} | types]

      ["", "", value_name, value | _comment], [{name, base_type, values} | types] ->
        [{name, base_type, [{parse_number(value), value_name} | values]} | types]
    end)
    # Back to CSV order: when two rows share a value the later one wins, weather_report lists 1 as
    # "forecast" (comment: "Deprecated use hourly_forecast instead") and then as "hourly_forecast".
    |> Enum.map(fn {name, base_type, values} -> {name, base_type, Enum.reverse(values)} end)
  end

  defp generated_types(types) do
    for {name, type} <- types do
      {to_string(name), to_string(type.base_type.name),
       Enum.map(type.values, fn {num, value} -> {num, value.name} end)}
    end
  end

  # Flattened to {type, :base_type} and {type, value} keys, so a difference names its entry.
  defp type_entries(types) do
    for {name, base_type, values} <- types,
        entry <- [
          {{name, :base_type}, base_type} | Enum.map(values, fn {num, value_name} -> {{name, num}, value_name} end)
        ],
        into: %{},
        do: entry
  end

  # A message row names the message, a field row has a field number and the subfield rows below it
  # have none. Section rows ("DEVICE FILE MESSAGES") have only the field type column set.
  defp csv_message_entries(csv_types) do
    [{"mesg_num", _base_type, mesg_nums}] = for {"mesg_num", _, _} = type <- csv_types, do: type
    mesg_nums = Map.new(mesg_nums, fn {num, name} -> {name, num} end)

    "Profile-Messages.csv"
    |> csv_rows()
    |> Enum.reduce([], fn
      [message | _columns], messages when message != "" ->
        [{message, []} | messages]

      ["", "", "" | _columns], messages ->
        messages

      ["", num | _columns] = row, [{message, fields} | messages] when num != "" ->
        [{message, [{row, []} | fields]} | messages]

      ["", "" | _columns] = row, [{message, [{field, subfields} | fields]} | messages] ->
        [{message, [{field, [row | subfields]} | fields]} | messages]
    end)
    |> Enum.flat_map(fn {message, fields} ->
      [{{message, :num}, Map.get(mesg_nums, message)} | Enum.map(fields, &csv_field_entry(message, &1))]
    end)
    |> Map.new()
  end

  defp csv_field_entry(message, {[_, num, name, _type, array | _columns] = row, subfields}) do
    entry =
      row
      |> csv_field_values()
      |> Map.merge(%{
        num: parse_number(num),
        array: parse_array(array),
        subfields: subfields |> Enum.reverse() |> Enum.map(&csv_subfield/1)
      })

    {{message, name}, entry}
  end

  defp csv_subfield([_, _, name | _columns] = row) do
    [ref_field_names, ref_field_values] = Enum.slice(row, 11, 2)
    ref_fields = Enum.zip(split(ref_field_names), split(ref_field_values))

    row |> csv_field_values() |> Map.merge(%{name: name, ref_fields: ref_fields})
  end

  # The scale, offset, units, bits and accumulate lists pair up with the components by position. A
  # field with one component keeps its scale, offset and units, with several it has none of its own.
  # Bits and accumulate exist only on components: session.avg_vam and lap.avg_vam list bits without
  # components, and ExtFit.Types.Field has nowhere to keep them.
  defp csv_field_values([_, _, _, type, _array, components, scale, offset, units, bits, accumulate | _columns]) do
    components = split(components)
    [scale, offset, bits] = Enum.map([scale, offset, bits], &(&1 |> split() |> Enum.map(fn v -> parse_number(v) end)))
    [units, accumulate] = Enum.map([units, accumulate], &split/1)

    %{
      type: type,
      scale: own_value(scale, components),
      offset: own_value(offset, components),
      units: own_value(units, components),
      components:
        components
        |> Enum.with_index()
        |> Enum.map(fn {name, index} ->
          {name, Enum.at(scale, index), Enum.at(offset, index), Enum.at(units, index), Enum.at(bits, index),
           Enum.at(accumulate, index) == "1"}
        end)
    }
  end

  defp own_value(_values, [_, _ | _] = _components), do: nil
  defp own_value([], _components), do: nil
  defp own_value([value], _components), do: value

  defp message_entries(messages) do
    for {name, message} <- messages,
        entry <- [
          {{to_string(name), :num}, message.num}
          | Enum.map(message.fields, fn {field_name, field} ->
              {{to_string(name), to_string(field_name)}, field_entry(field)}
            end)
        ],
        into: %{},
        do: entry
  end

  defp field_entry(field) do
    field
    |> field_values()
    |> Map.merge(%{num: field.num, array: field.array, subfields: Enum.map(field.subfields, &subfield_entry/1)})
  end

  defp subfield_entry(subfield) do
    ref_fields = Enum.map(subfield.ref_fields, &{to_string(&1.name), &1.value})

    subfield |> field_values() |> Map.merge(%{name: to_string(subfield.name), ref_fields: ref_fields})
  end

  defp field_values(field) do
    %{
      type: to_string(field.type.name),
      scale: field.scale,
      offset: field.offset,
      units: field.units,
      components:
        Enum.map(
          field.components,
          &{to_string(&1.name), &1.scale, &1.offset, &1.units, &1.bits, &1.is_accumulated == true}
        )
    }
  end

  # The entries whose expected and generated values differ, as {key, expected, generated}.
  defp differences(expected, generated) do
    for key <- (Map.keys(expected) ++ Map.keys(generated)) |> Enum.uniq() |> Enum.sort(),
        Map.get(expected, key, :missing) != Map.get(generated, key, :missing),
        do: {key, Map.get(expected, key, :missing), Map.get(generated, key, :missing)}
  end

  # Drops the header row.
  defp csv_rows(name), do: @profile_dir |> Path.join(name) |> File.stream!() |> CSV.decode!() |> Enum.drop(1)

  defp split(value), do: String.split(value, ",", trim: true)

  defp parse_array(""), do: false
  defp parse_array("[N]"), do: true
  defp parse_array("[" <> size), do: size |> String.trim_trailing("]") |> String.to_integer()

  # Some values carry a leading space (" 3927").
  defp parse_number(value), do: value |> String.trim() |> parse_trimmed_number()

  defp parse_trimmed_number("0x" <> hex), do: String.to_integer(hex, 16)

  defp parse_trimmed_number(value) do
    case Integer.parse(value) do
      {integer, ""} -> integer
      _ -> String.to_float(value)
    end
  end
end
