defmodule ExtFit.DecodeStreamFilterTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias ExtFit.CRC
  alias ExtFit.Decode
  alias ExtFit.DecodeError
  alias ExtFit.Record
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Record.FitHeader
  alias ExtFit.Types.DevField

  @files ExtFit.Fixtures.dir()
  @option_sets [[], [expand_components: false], [processors: []]]
  @all_framing [:header, :definition, :crc]
  # Every subset of the framing kinds.
  @framings for a <- [[], [:header]], b <- [[], [:definition]], c <- [[], [:crc]], do: a ++ b ++ c
  # Absent from most files and not messages a fixture is built around.
  @candidate_absent [:exd_screen_configuration, :slave_device, :hrv, :three_d_sensor_calibration]
  # Files bigger than this get a sample of the name sets instead of all of them.
  @large_bytes 20_000
  # Files up to this size also take every framing subset with `nil` and `[:record]`.
  @sweep_bytes 5_000

  describe "a filtered stream" do
    # Decodes every fixture many times, which can take over 60 seconds on a 4-core CI runner.
    @tag timeout: 300_000
    test "yields what the unfiltered stream yields for the kept kinds, for every fixture and option set" do
      # Decoded in tasks, which copy the records: only `===` is compared here, not shared terms.
      fixtures =
        @option_sets
        |> Task.async_stream(
          fn opts ->
            for fixture <- ExtFit.Fixtures.decoded(opts), crcs_match?(fixture.records), do: {opts, fixture}
          end,
          timeout: :infinity
        )
        |> Enum.flat_map(fn {:ok, fixtures} -> fixtures end)

      results =
        fixtures
        |> Task.async_stream(&mismatches/1, ordered: false, timeout: :infinity)
        |> Enum.map(fn {:ok, result} -> result end)

      assert Enum.flat_map(results, &elem(&1, 1)) == []
      assert results |> Enum.map(&elem(&1, 0)) |> Enum.sum() > 1_000
    end
  end

  describe "the framing default" do
    setup do
      input = fixture("Activity.fit")
      assert {:ok, records} = Decode.decode(input)
      %{input: input, records: records}
    end

    test "is every framing record without only", %{input: input, records: records} do
      assert Enum.to_list(Decode.stream(input)) === records
    end

    test "is none with only", %{input: input, records: records} do
      streamed = Enum.to_list(Decode.stream(input, only: [:record]))

      assert streamed != []
      assert Enum.all?(streamed, &match?(%FitData{}, &1))
      assert streamed === Enum.filter(records, &(is_struct(&1, FitData) and Record.name(&1) == :record))
    end

    test "is every framing record with only: nil, as without only", %{input: input, records: records} do
      assert Enum.to_list(Decode.stream(input, only: nil)) === records

      assert Enum.to_list(Decode.stream(input, only: nil, framing: [])) ===
               Enum.filter(records, &is_struct(&1, FitData))
    end

    test "is none with an empty only", %{input: input} do
      assert Enum.to_list(Decode.stream(input, only: [])) == []
    end

    test "yields every data record and no framing for framing: [] without only", %{input: input, records: records} do
      assert Enum.to_list(Decode.stream(input, framing: [])) === Enum.filter(records, &is_struct(&1, FitData))
    end

    test "yields the listed framing records with only", %{input: input, records: records} do
      streamed = Enum.to_list(Decode.stream(input, only: [:lap], framing: [:header, :crc]))

      assert streamed === expected(records, [:lap], [:header, :crc])
      assert Enum.any?(streamed, &match?(%FitHeader{}, &1))
      assert Enum.any?(streamed, &match?(%FitCrc{}, &1))
      assert Enum.any?(streamed, &match?(%FitData{}, &1))
    end
  end

  describe "the records kept" do
    test "share their equal fields with the previous record of the message, as unfiltered ones do" do
      shared? = fn [first, second] ->
        first.fields |> Enum.zip(second.fields) |> Enum.any?(fn {a, b} -> :erts_debug.same(a, b) end)
      end

      pairs = "Activity.fit" |> fixture() |> Decode.stream(only: [:record]) |> Stream.chunk_every(2, 1, :discard)

      assert Enum.any?(pairs, shared?)
    end
  end

  describe "validation" do
    setup do
      %{input: fixture("Activity.fit")}
    end

    test "raises when stream/2 is called, not when it is consumed", %{input: input} do
      assert_raise ArgumentError, ~r/only/, fn -> Decode.stream(input, only: [:not_a_message]) end
      assert_raise ArgumentError, ~r/only/, fn -> Decode.stream(input, only: ["record"]) end
      assert_raise ArgumentError, ~r/only/, fn -> Decode.stream(input, only: [:record, 12]) end
      assert_raise ArgumentError, ~r/only/, fn -> Decode.stream(input, only: :record) end
      assert_raise ArgumentError, ~r/framing/, fn -> Decode.stream(input, framing: [:footer]) end
      assert_raise ArgumentError, ~r/framing/, fn -> Decode.stream(input, framing: :header) end

      assert_raise ArgumentError, ~r/framing/, fn ->
        Decode.stream(input, only: [:record], framing: [:header, "crc"])
      end
    end

    test "names the entry that is not valid", %{input: input} do
      error = assert_raise ArgumentError, fn -> Decode.stream(input, only: [:record, :not_a_message]) end
      assert error.message =~ ":not_a_message"

      error = assert_raise ArgumentError, fn -> Decode.stream(input, framing: [:header, :footer]) end
      assert error.message =~ ":footer"
    end

    test "accepts every message of the profile" do
      names = Map.keys(ExtFit.Profile.Messages.messages())

      assert <<>> |> Decode.stream(only: names) |> is_function()
    end
  end

  describe "decode/2" do
    test "raises ArgumentError for only and framing" do
      input = fixture("Activity.fit")

      assert_raise ArgumentError, ~r/only/, fn -> Decode.decode(input, only: [:record]) end
      assert_raise ArgumentError, ~r/framing/, fn -> Decode.decode(input, framing: [:header]) end
      assert_raise ArgumentError, ~r/only/, fn -> Decode.decode!(input, only: [:record]) end
    end

    test "still ignores other unknown options" do
      input = fixture("Activity.fit")

      assert Decode.decode(input, unknown: true) === Decode.decode(input)
    end
  end

  describe "a framing error with only and verify_crc: false" do
    test "raises the DecodeError decode/2 returns, after the kept records" do
      truncated = binary_part(fixture("Activity.fit"), 0, 500)
      error_fixtures = Enum.map(ExtFit.Fixtures.invalid(), &fixture(Path.join("invalid", &1)))

      errored =
        for input <- [truncated, fixture("strava-android-app-201.10-b1218918.fit") | error_fixtures],
            {:error, reason, records, rest} <- [Decode.decode(input, verify_crc: false)],
            names <- name_sets_for_error(records),
            reduce: 0 do
          count ->
            filtered = expected(records, names, [])

            assert {%DecodeError{reason: ^reason, rest: ^rest}, ^filtered} =
                     drain(Decode.stream(input, verify_crc: false, only: names))

            assert {%DecodeError{reason: ^reason, rest: ^rest}, all} =
                     drain(Decode.stream(input, verify_crc: false, only: names, framing: @all_framing))

            assert all === expected(records, names, @all_framing)
            count + 1
        end

      assert errored >= 10
    end

    test "a data message cut short raises the same error with its messages skipped" do
      input = fixture("Activity.fit")
      body = binary_part(input, 0, byte_size(input) - 2)

      for cut <- 1..60 do
        truncated = binary_part(body, 0, byte_size(body) - cut)
        assert {:error, reason, records, rest} = Decode.decode(truncated, verify_crc: false)

        for names <- [[:record], [:lap], [:session], [:file_id], [:hrv]] do
          assert {%DecodeError{reason: ^reason, rest: ^rest}, emitted} =
                   drain(Decode.stream(truncated, verify_crc: false, only: names))

          assert emitted === expected(records, names, [])
        end
      end
    end
  end

  describe "compressed timestamps" do
    test "stay correct when only the compressed messages are kept" do
      %{input: input, records: records} = ExtFit.Fixtures.decoded!("compressed-speed-distance.fit")

      data = Enum.filter(records, &is_struct(&1, FitData))

      compressed =
        data
        |> Enum.filter(&(&1.time_offset != nil))
        |> Enum.map(&Record.name/1)
        |> Enum.uniq()
        |> Enum.filter(&is_atom/1)

      full = data |> Enum.filter(&(&1.time_offset == nil)) |> Enum.map(&Record.name/1) |> Enum.uniq()

      assert compressed != []
      assert full -- compressed != [], "the file has messages with a full timestamp too"
      assert Enum.any?(data, &(Record.name(&1) in compressed and Enum.any?(&1.fields, fn fd -> timestamp?(fd) end)))

      kept = Enum.to_list(Decode.stream(input, only: compressed))

      assert kept === Enum.filter(data, &(Record.name(&1) in compressed))
      assert Enum.any?(kept, &(&1.time_offset != nil))

      timestamps = fn records ->
        for %FitData{time_offset: offset} = r <- records, offset != nil, do: timestamp_values(r)
      end

      assert timestamps.(kept) == timestamps.(data)
    end

    test "a skipped message with a timestamp field moves the clock of the compressed ones after it" do
      %{input: input, records: records} = ExtFit.Fixtures.decoded!("compressed-speed-distance.fit")

      data = Enum.filter(records, &is_struct(&1, FitData))
      full = data |> Enum.filter(&(&1.time_offset == nil)) |> Enum.map(&Record.name/1) |> Enum.uniq()

      for name <- full, is_atom(name) do
        assert Enum.to_list(Decode.stream(input, only: [name])) === Enum.filter(data, &(Record.name(&1) == name))
      end
    end

    # A record of local 0 sets the clock to 1000 (offset 8 in the 5 bit window), then an event is skipped and
    # a record of its own local message type follows, with a compressed header.
    test "a skipped message with a compressed header moves the clock of the kept ones after it" do
      body =
        definition(0, 20, [{253, 4, 0x86}, {3, 1, 0x02}]) <>
          definition(1, 21, [{0, 1, 0x00}]) <>
          definition(2, 20, [{3, 1, 0x02}]) <>
          <<0, 1000::little-32, 60>> <>
          <<compressed_header(1, 10), 0>> <>
          <<compressed_header(2, 9), 61>>

      assert [1033] = assert_kept_like_unfiltered(file(body), [:record])
    end

    # The invalid timestamp of the skipped event leaves the clock at 1000.
    test "a skipped message with an invalid timestamp leaves the clock of the kept ones after it" do
      body =
        definition(0, 20, [{253, 4, 0x86}, {3, 1, 0x02}]) <>
          definition(1, 21, [{253, 4, 0x86}, {0, 1, 0x00}]) <>
          definition(2, 20, [{3, 1, 0x02}]) <>
          <<0, 1000::little-32, 60>> <>
          <<1, 0xFFFFFFFF::little-32, 0>> <>
          <<compressed_header(2, 9), 61>>

      assert [1001] = assert_kept_like_unfiltered(file(body), [:record])
    end

    # The timestamp field of a message without a profile definition is no timestamp: the record of 500
    # anchors the clock, the unknown message of 1000 leaves it there.
    test "a skipped unknown message with a field 253 leaves the clock of the kept ones after it" do
      body =
        definition(0, 20, [{253, 4, 0x86}, {3, 1, 0x02}]) <>
          definition(1, 65_000, [{253, 4, 0x86}, {0, 1, 0x00}]) <>
          definition(2, 20, [{3, 1, 0x02}]) <>
          <<0, 500::little-32, 60>> <>
          <<1, 1000::little-32, 0>> <>
          <<compressed_header(2, 9), 61>>

      assert [521] = assert_kept_like_unfiltered(file(body), [:record])
    end
  end

  describe "developer data" do
    test "decodes the developer fields of a kept message whose description is not kept" do
      %{input: input, records: records} = ExtFit.Fixtures.decoded!("DeveloperData.fit")

      kept = Enum.to_list(Decode.stream(input, only: [:record]))

      assert kept === Enum.filter(records, &(is_struct(&1, FitData) and Record.name(&1) == :record))
      dev_fields = for %FitData{fields: fields} <- kept, %{field: %DevField{}} = fd <- fields, do: fd
      assert dev_fields != []
      assert Enum.all?(dev_fields, &(&1.value != nil))
    end

    test "yields the developer data messages only when listed" do
      %{input: input, records: records} = ExtFit.Fixtures.decoded!("DeveloperData.fit")

      assert Enum.to_list(Decode.stream(input, only: [:developer_data_id])) ===
               Enum.filter(records, &(is_struct(&1, FitData) and Record.name(&1) == :developer_data_id))

      assert Enum.to_list(Decode.stream(input, only: [:field_description, :record])) ===
               Enum.filter(records, &(is_struct(&1, FitData) and Record.name(&1) in [:field_description, :record]))
    end
  end

  # `{cases checked, contexts of the cases whose filtered stream differs from the unfiltered records}`
  defp mismatches({opts, %{name: name, input: input, records: records}}) do
    cases = Enum.with_index(cases(records, byte_size(input)))

    failed =
      for {{names, framing}, index} <- cases,
          Enum.to_list(Decode.stream(input, opts ++ filter_opts(names, framing))) !==
            expected(records, names, framing) do
        "#{name} #{inspect(opts)} only: #{inspect(names)} framing: #{inspect(framing)} (case #{index})"
      end

    {length(cases), failed}
  end

  defp filter_opts(nil, framing), do: [framing: framing]
  defp filter_opts(names, framing), do: [only: names, framing: framing]

  defp expected(records, names, framing) do
    Enum.filter(records, fn
      %FitHeader{} -> :header in framing
      %FitDefinition{} -> :definition in framing
      %FitCrc{} -> :crc in framing
      %FitData{} = record -> names == nil or Record.name(record) in names
    end)
  end

  # `{names | nil, framing}` pairs. A file's name sets are each message alone, all but one, `[:record]`
  # and names it doesn't have. The framing rotates through the subsets, and the first name sets take all
  # of them. A large file takes only a sample of its name sets.
  defp cases(records, size) do
    present = for %FitData{} = record <- records, uniq: true, do: Record.name(record)
    present = Enum.filter(present, &is_atom/1)
    absent = Enum.reject(@candidate_absent, &(&1 in present))

    sets =
      [nil, [:record]] ++
        Enum.map(present, &[&1]) ++
        Enum.map(present, &(present -- [&1])) ++
        [Enum.take(absent, 2), Enum.take(absent, 1) ++ Enum.take(present, 1), present]

    if size > @large_bytes do
      sampled = [nil, [:record], Enum.take(present, 1), present -- Enum.take(present, -1), Enum.take(absent, 2)]
      rotate(Enum.uniq(sampled), 3)
    else
      sets = Enum.uniq(sets)

      sweeps =
        if size <= @sweep_bytes,
          do: for(framing <- @framings, names <- [nil, [:record]], do: {names, framing}),
          else: []

      Enum.uniq(sweeps ++ rotate(sets, 0))
    end
  end

  # Each name set with the next framing subset, starting at the `shift`th.
  defp rotate(sets, shift) do
    sets
    |> Enum.with_index(shift)
    |> Enum.map(fn {names, index} -> {names, Enum.at(@framings, rem(index, length(@framings)))} end)
  end

  defp name_sets_for_error(records) do
    present = for %FitData{} = record <- records, uniq: true, do: Record.name(record)
    present = Enum.filter(present, &is_atom/1)

    Enum.uniq([[:record], present, Enum.take(present, 1), Enum.take(present, -1), [:hrv]])
  end

  # A definition of local message `local` with fields `{num, size, base type byte}`, little endian.
  defp definition(local, global_mesg_num, fields) do
    field_defs = for {num, size, base_type_byte} <- fields, into: <<>>, do: <<num, size, base_type_byte>>

    <<0x40 ||| local, 0, 0, global_mesg_num::little-16, length(fields)>> <> field_defs
  end

  defp compressed_header(local, time_offset), do: 0x80 ||| local <<< 5 ||| time_offset

  # A file of the data `body`, with a 12 byte header and the file CRC.
  defp file(body) do
    data = <<12, 0x20, 2132::little-16, byte_size(body)::little-32, ".FIT">> <> body

    data <> <<CRC.crc(data)::little-16>>
  end

  # Asserts the records `names` of the stream are the ones of the unfiltered stream, and returns the
  # timestamps of the compressed ones among them, as decoded without processors.
  defp assert_kept_like_unfiltered(input, names) do
    assert {:ok, records} = Decode.decode(input, processors: [])
    kept = Enum.to_list(Decode.stream(input, only: names, processors: []))

    assert kept === Enum.filter(records, &(is_struct(&1, FitData) and Record.name(&1) in names))

    for %FitData{time_offset: offset} = record <- kept,
        offset != nil,
        {_raw_value, value} <- timestamp_values(record) do
      value
    end
  end

  defp timestamp?(%{field: %{name: :timestamp}}), do: true
  defp timestamp?(_field_data), do: false

  defp timestamp_values(%FitData{fields: fields}), do: for(fd <- fields, timestamp?(fd), do: {fd.raw_value, fd.value})

  defp fixture(name), do: File.read!(Path.join(@files, name))

  defp crcs_match?(records) do
    not Enum.any?(records, fn
      %FitCrc{matched: false} -> true
      %FitHeader{crc: %FitCrc{matched: false}} -> true
      _record -> false
    end)
  end

  # `{:done | exception, records emitted before it}`
  defp drain(stream) do
    parent = self()

    result =
      try do
        Enum.each(stream, &send(parent, {:record, &1}))
        :done
      rescue
        error in DecodeError -> error
      end

    {result, receive_records([])}
  end

  defp receive_records(records) do
    receive do
      {:record, record} -> receive_records([record | records])
    after
      0 -> Enum.reverse(records)
    end
  end
end
