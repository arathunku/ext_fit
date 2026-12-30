defmodule ExtFit.DecodeStreamTest do
  use ExUnit.Case, async: true

  alias ExtFit.CRC
  alias ExtFit.Decode
  alias ExtFit.DecodeError
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitHeader

  @files ExtFit.Fixtures.dir()
  @option_sets [[], [expand_components: false], [processors: []]]

  @error_fixtures Enum.map(ExtFit.Fixtures.invalid(), &Path.join("invalid", &1)) ++
                    ["strava-android-app-201.10-b1218918.fit"]

  describe "a valid file" do
    # Decodes every fixture many times, which can take over 60 seconds on a 4-core CI runner.
    @tag timeout: 300_000
    test "streams the records decode/2 returns, under each option set" do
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

      differing =
        fixtures
        |> Task.async_stream(
          fn {opts, %{name: name, input: input, records: records}} ->
            if Enum.to_list(Decode.stream(input, opts)) === records, do: [], else: ["#{name} with #{inspect(opts)}"]
          end,
          ordered: false,
          timeout: :infinity
        )
        |> Enum.flat_map(fn {:ok, differing} -> differing end)

      assert differing == []
      assert length(fixtures) > 40
    end

    test "streams chained files" do
      input = fixture("Activity.fit")
      chained = input <> fixture("Activity.fit") <> input

      assert {:ok, records} = Decode.decode(chained)
      assert Enum.count(records, &match?(%FitHeader{}, &1)) == 3
      assert Enum.to_list(Decode.stream(chained)) === records
    end

    test "a 14 byte header with a header CRC of 0 is not checked" do
      input = file_with_14_byte_header(fixture("Activity.fit"), 0)

      assert {:ok, records} = Decode.decode(input)
      assert Enum.to_list(Decode.stream(input)) === records
    end

    test "a 14 byte header with a matching header CRC streams" do
      input = file_with_14_byte_header(fixture("Activity.fit"))

      assert {:ok, [%FitHeader{crc: %FitCrc{matched: true}} | _] = records} = Decode.decode(input)
      assert Enum.to_list(Decode.stream(input)) === records
    end
  end

  describe "a CRC mismatch" do
    test "is raised for every fixture that has one, before the records of the file it is in" do
      mismatched =
        for %{name: name, input: input, records: records} <- ExtFit.Fixtures.decoded(),
            not crcs_match?(records),
            do: {name, input, records}

      assert length(mismatched) >= 2

      for {name, input, records} <- mismatched do
        assert {%DecodeError{reason: reason, rest: rest}, emitted} = drain(Decode.stream(input))
        assert reason in ["File CRC mismatch", "Header CRC mismatch"], name
        assert String.ends_with?(input, rest), name
        assert crcs_match?(emitted), name
        assert emitted === Enum.take(records, length(emitted)), name

        assert {:ok, records} = Decode.decode(input, verify_crc: false)
        assert Enum.to_list(Decode.stream(input, verify_crc: false)) === records
      end
    end

    test "of the only file raises before the first record" do
      input = fixture("invalid/activity-filecrc.fit")

      assert {:ok, [_ | _]} = Decode.decode(input)

      error = assert_raise DecodeError, fn -> Enum.take(Decode.stream(input), 1) end
      assert %DecodeError{reason: "File CRC mismatch", rest: ^input} = error
    end

    test "of the file CRC is raised with its own reason, a stored 0 included" do
      input = fixture("Activity.fit")
      body = binary_part(input, 0, byte_size(input) - 2)

      for crc <- [<<0, 0>>, <<1, 2>>] do
        bad = body <> crc
        error = assert_raise DecodeError, fn -> Enum.take(Decode.stream(bad), 1) end
        assert %DecodeError{reason: "File CRC mismatch", rest: ^bad} = error
      end
    end

    test "of the header CRC is raised with its own reason" do
      input = file_with_14_byte_header(fixture("Activity.fit"), 1234)

      error = assert_raise DecodeError, fn -> Enum.take(Decode.stream(input), 1) end
      assert %DecodeError{reason: "Header CRC mismatch", rest: ^input} = error

      assert {:ok, records} = Decode.decode(input, verify_crc: false)
      assert Enum.to_list(Decode.stream(input, verify_crc: false)) === records
    end

    test "in the second file leaves the first file's records emitted" do
      good = fixture("Activity.fit")
      bad = binary_part(good, 0, byte_size(good) - 1) <> <<0xFF>>
      chained = good <> bad

      assert {:ok, records} = Decode.decode(good)
      assert {%DecodeError{reason: "File CRC mismatch", rest: ^bad}, ^records} = drain(Decode.stream(chained))

      assert {:ok, chained_records} = Decode.decode(chained, verify_crc: false)
      assert Enum.to_list(Decode.stream(chained, verify_crc: false)) === chained_records
    end
  end

  describe "a truncated file" do
    test "raises before the first record when the CRC is missing" do
      input = fixture("Activity.fit")

      for cut <- [1, 2, 3, 40] do
        truncated = binary_part(input, 0, byte_size(input) - cut)
        error = assert_raise DecodeError, fn -> Enum.take(Decode.stream(truncated), 1) end
        assert %DecodeError{reason: "Mismatch to read fit CRC", rest: ^truncated} = error
      end
    end

    test "raises the header error when the CRC cannot be located" do
      for input <- [<<>>, <<14, 16, 0>>, <<9, 0::size(88)>>] do
        assert {:error, reason, [], rest} = Decode.decode(input)
        error = assert_raise DecodeError, fn -> Enum.take(Decode.stream(input), 1) end
        assert %DecodeError{reason: ^reason, rest: ^rest} = error
      end
    end
  end

  describe "a framing error with verify_crc: false" do
    test "is raised after the records decode/2 returns" do
      truncated = binary_part(fixture("Activity.fit"), 0, 500)

      inputs = [truncated | Enum.map(@error_fixtures, &fixture/1)]

      errored =
        for input <- inputs,
            {:error, reason, records, rest} <- [Decode.decode(input, verify_crc: false)],
            reduce: 0 do
          count ->
            assert records != []

            assert {%DecodeError{reason: ^reason, rest: ^rest}, ^records} =
                     drain(Decode.stream(input, verify_crc: false))

            count + 1
        end

      assert errored >= 5
    end

    test "is not raised when the consumer stops earlier" do
      input = fixture("2023-06-04-garmin-955-running.fit")
      truncated = binary_part(input, 0, byte_size(input) - 1000)

      assert {:error, _reason, records, _rest} = Decode.decode(truncated, verify_crc: false)
      stream = Decode.stream(truncated, verify_crc: false)

      assert Enum.take(stream, 5) === Enum.take(records, 5)
      assert_raise DecodeError, fn -> Enum.to_list(stream) end
    end
  end

  describe "a framing error with verify_crc: true" do
    test "in the header of a later file is raised after the records of the files before it" do
      input = fixture("invalid/activity-settings-corruptheader.fit")

      assert {:error, reason, records, rest} = Decode.decode(input)
      assert length(records) == 34

      assert {%DecodeError{reason: ^reason, rest: ^rest}, ^records} = drain(Decode.stream(input))
    end

    test "in the body of a file whose CRCs match is raised after decode/2's records" do
      input = fixture("Activity.fit")
      # The record header at 751 becomes a data message of local message 15, which nothing defines.
      body = binary_part(input, 0, 751) <> <<0x0F>> <> binary_part(input, 752, byte_size(input) - 754)
      corrupted = body <> <<CRC.crc(body)::little-16>>

      assert {:error, "Missing mesg num: 15", records, rest} = Decode.decode(corrupted)
      assert {%DecodeError{reason: "Missing mesg num: 15", rest: ^rest}, ^records} = drain(Decode.stream(corrupted))
      assert rest != <<>>
    end

    test "the header CRC is reported before the file CRC" do
      input = file_with_14_byte_header(fixture("Activity.fit"), 1234)
      bad = binary_part(input, 0, byte_size(input) - 1) <> <<0xFF>>

      error = assert_raise DecodeError, fn -> Enum.take(Decode.stream(bad), 1) end
      assert %DecodeError{reason: "Header CRC mismatch", rest: ^bad} = error
    end
  end

  test "DecodeError message is the reason and the size of rest" do
    assert Exception.message(%DecodeError{reason: "File CRC mismatch", rest: <<1, 2, 3>>}) ==
             "File CRC mismatch (3 bytes left)"
  end

  defp fixture(name), do: File.read!(Path.join(@files, name))

  defp crcs_match?(records) do
    not Enum.any?(records, fn
      %FitCrc{matched: false} -> true
      %FitHeader{crc: %FitCrc{matched: false}} -> true
      _record -> false
    end)
  end

  # Rewrites a file with a 12 byte header as one with a 14 byte header and a correct file CRC.
  defp file_with_14_byte_header(input, header_crc \\ nil) do
    <<12, header::binary-size(11), rest::binary>> = input
    header = <<14, header::binary>>
    body = binary_part(rest, 0, byte_size(rest) - 2)
    data = header <> <<header_crc || CRC.crc(header)::little-16>> <> body

    data <> <<CRC.crc(data)::little-16>>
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
