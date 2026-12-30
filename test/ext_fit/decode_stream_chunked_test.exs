defmodule ExtFit.DecodeStreamChunkedTest do
  use ExUnit.Case, async: true

  alias ExtFit.CRC
  alias ExtFit.Decode
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitHeader

  @moduletag :capture_log

  @files ExtFit.Fixtures.dir()
  @small_file 20_000
  @option_sets [[], [only: [:lap, :session]], [only: [:record], framing: [:header, :crc]]]

  defmodule RaiseOnLap do
    @moduledoc false
    @behaviour ExtFit.Processor

    @impl true
    def process_record(%FitData{def_mesg: %{mesg_type: %{name: :lap}}}), do: raise("processor failed")
    def process_record(record), do: record

    @impl true
    def process_field_data(field_data), do: field_data
  end

  defmodule ExitOnLap do
    @moduledoc false
    @behaviour ExtFit.Processor

    @impl true
    def process_record(%FitData{def_mesg: %{mesg_type: %{name: :lap}}}), do: exit(:processor_failed)
    def process_record(record), do: record

    @impl true
    def process_field_data(field_data), do: field_data
  end

  defmodule ThrowOnLap do
    @moduledoc false
    @behaviour ExtFit.Processor

    @impl true
    def process_record(%FitData{def_mesg: %{mesg_type: %{name: :lap}}}), do: throw(:processor_failed)
    def process_record(record), do: record

    @impl true
    def process_field_data(field_data), do: field_data
  end

  describe "the records of a valid file" do
    # Decodes every fixture many times, which can take over 60 seconds on a 4-core CI runner.
    @tag timeout: 300_000
    test "equal the binary stream's for every chunk size, under each option set" do
      fixtures =
        for %{name: name, input: input, records: records} <- ExtFit.Fixtures.decoded(),
            crcs_match?(records),
            do: {name, input}

      differing =
        fixtures
        |> Task.async_stream(
          fn {name, input} ->
            for opts <- @option_sets,
                expected = run(Decode.stream(input, opts)),
                size <- chunk_sizes(input),
                run(Decode.stream(chunked(input, size), opts)) !== expected,
                do: "#{name} chunked by #{size} with #{inspect(opts)}"
          end,
          ordered: false,
          timeout: :infinity
        )
        |> Enum.flat_map(fn {:ok, differing} -> differing end)

      assert differing == []
      assert length(fixtures) > 30
    end

    test "equal the binary stream's for a chain of files with developer data, chunked by 64" do
      input = fixture("garmin-fr935-cr.fit")
      expected = run(Decode.stream(input))

      assert {:done, records} = expected
      assert Enum.count(records, &match?(%FitHeader{}, &1)) == 7
      assert run(Decode.stream(chunked(input, 64))) === expected
    end

    @tag :slow
    @tag timeout: 300_000
    test "equal the binary stream's for every fixture at every chunk size" do
      sizes = [1, 2, 3, 7, 64, 4096]

      matching =
        Map.new(
          for %{name: name, records: records} <- ExtFit.Fixtures.decoded(), crcs_match?(records), do: {name, true}
        )

      differing =
        ExtFit.Fixtures.paths()
        |> Task.async_stream(
          fn path ->
            input = File.read!(path)
            name = Path.relative_to(path, ExtFit.Fixtures.dir())
            opt_sets = if matching[name], do: [[], [verify_crc: false]], else: [[verify_crc: false]]

            for opts <- opt_sets,
                expected = run(Decode.stream(input, opts)),
                size <- sizes ++ [max(byte_size(input), 1)],
                # drain_on_error: true, so an error's rest runs to the end of the input like the binary's.
                run(Decode.stream(chunked(input, size), [drain_on_error: true] ++ opts)) !== expected,
                do: "#{name} chunked by #{size} with #{inspect(opts)}"
          end,
          ordered: false,
          timeout: :infinity
        )
        |> Enum.flat_map(fn {:ok, differing} -> differing end)

      assert differing == []
    end

    test "equal the binary stream's with chunk boundaries at every offset of the header" do
      for input <- [fixture("Activity.fit"), file_with_14_byte_header(fixture("Activity.fit"))],
          split <- 1..16 do
        <<first::binary-size(^split), second::binary>> = input
        assert run(Decode.stream([first, second])) === run(Decode.stream(input)), "split at #{split}"
      end
    end

    test "equal the binary stream's with the file CRC split across chunks" do
      input = fixture("Activity.fit")
      body_size = byte_size(input) - 2

      for split <- [body_size - 1, body_size, body_size + 1] do
        <<first::binary-size(^split), second::binary>> = input
        assert {:done, [_ | _] = records} = run(Decode.stream([first, second]))
        assert records === elem(run(Decode.stream(input)), 1)
        assert %FitCrc{matched: true} = List.last(records)
      end
    end

    test "stream chained files across chunk boundaries" do
      input = fixture("Activity.fit")
      chained = input <> input <> input
      expected = run(Decode.stream(chained))

      assert {:done, records} = expected
      assert Enum.count(records, &match?(%FitHeader{}, &1)) == 3

      for size <- [1, 100, byte_size(input) - 1, byte_size(input), byte_size(input) + 1, byte_size(chained)] do
        assert run(Decode.stream(chunked(chained, size))) === expected, "chunked by #{size}"
      end
    end

    test "empty chunks are skipped" do
      input = fixture("Activity.fit")
      <<first::binary-size(100), second::binary>> = input

      assert run(Decode.stream([<<>>, first, <<>>, <<>>, second, <<>>])) === run(Decode.stream(input))
    end

    test "a list of binaries is an input" do
      input = fixture("Activity.fit")

      assert {:done, [_ | _]} = result = run(Decode.stream([input]))
      assert result === run(Decode.stream(input))
    end

    test "a header CRC stored as 0 is not checked" do
      input = file_with_14_byte_header(fixture("Activity.fit"), 0)

      assert run(Decode.stream(chunked(input, 5))) === run(Decode.stream(input))
      assert {:done, [_ | _]} = run(Decode.stream(chunked(input, 5)))
    end
  end

  describe "a framing error with verify_crc: false and drain_on_error: true" do
    # Decodes every fixture many times, which can take over 60 seconds on a 4-core CI runner.
    @tag timeout: 300_000
    test "has the reason, the records and the rest of the binary stream, for every fixture and chunk size" do
      opts = [verify_crc: false, drain_on_error: true]

      differing =
        ExtFit.Fixtures.paths()
        |> Task.async_stream(
          fn path ->
            input = File.read!(path)
            expected = run(Decode.stream(input, opts))

            for size <- chunk_sizes(input),
                run(Decode.stream(chunked(input, size), opts)) !== expected,
                do: "#{Path.basename(path)} chunked by #{size}"
          end,
          ordered: false,
          timeout: :infinity
        )
        |> Enum.flat_map(fn {:ok, differing} -> differing end)

      assert differing == []
    end

    test "truncated at every byte of Activity.fit" do
      input = fixture("Activity.fit")
      opts = [verify_crc: false, drain_on_error: true]

      for cut <- 0..(byte_size(input) - 1), size <- [1, 7] do
        truncated = binary_part(input, 0, cut)
        expected = run(Decode.stream(truncated, opts))

        assert {{_reason, _rest}, _records} = expected

        assert run(Decode.stream(chunked(truncated, size), opts)) === expected, "cut #{cut}, chunks #{size}"
      end
    end

    test "in a header has the file's start and the rest of the input as rest" do
      opts = [verify_crc: false, drain_on_error: true]

      for input <- [<<9, 0::size(160)>>, <<14, 16, 0>>, fixture("Activity.fit") <> <<1, 2, 3>>] do
        expected = run(Decode.stream(input, opts))

        for size <- [1, 3, 5, byte_size(input)] do
          assert run(Decode.stream(chunked(input, size), opts)) === expected
        end
      end

      assert {{"Invalid header size: 9", rest}, []} =
               run(Decode.stream(chunked(<<9, 0::size(160)>>, 3), drain_on_error: true))

      assert rest == <<9, 0::size(160)>>
    end
  end

  describe "a framing error with the default CRC check or drain_on_error: false" do
    test "of a file cut in its body, with drain_on_error: true, is the one decode/2 returns" do
      input = fixture("Activity.fit")

      for cut <- [100, 400, byte_size(input) - 40], size <- [1, 7, 64] do
        truncated = binary_part(input, 0, cut)
        assert {:error, reason, [_ | _] = records, rest} = Decode.decode(truncated)

        assert {{^reason, ^rest}, ^records} = run(Decode.stream(chunked(truncated, size), drain_on_error: true)),
               "cut #{cut}, chunks #{size}"
      end
    end

    test "after a file ends has the trailing bytes as rest" do
      input = fixture("Activity.fit")
      trailing = input <> <<1, 2, 3>>

      assert {{"Not enough bytes for a FIT header", <<1, 2, 3>>}, [_ | _]} =
               run(Decode.stream(chunked(trailing, 2), verify_crc: false))
    end
  end

  describe "drain_on_error" do
    test "is false by default: rest holds the bytes read, a prefix of the binary stream's rest" do
      for input <- [file_with_bad_first_record(), file_with_trailing_garbage()],
          size <- [7, 100, 1000],
          opts <- [[verify_crc: false], [verify_crc: false, drain_on_error: false]] do
        chunks = chunked(input, size)
        assert {{reason, rest}, records} = run(Decode.stream(counting_source(chunks), opts))
        pulled = Enum.max(receive_pulled([]))
        read = chunks |> Enum.take(pulled) |> IO.iodata_length()

        assert {{^reason, binary_rest}, ^records} = run(Decode.stream(input, opts))
        start = byte_size(input) - byte_size(binary_rest)

        assert rest == binary_part(input, start, read - start), "chunked by #{size} with #{inspect(opts)}"
        assert byte_size(rest) <= byte_size(binary_rest)
      end
    end

    test "is false by default: the source is not read past the failure and is closed once" do
      for input <- [file_with_bad_first_record(), file_with_trailing_garbage()],
          drain_opts <- [[], [drain_on_error: false]] do
        chunks = chunked(input, 100)

        assert {{_reason, rest}, [_ | _]} =
                 run(Decode.stream(counting_source(chunks), [verify_crc: false] ++ drain_opts))

        pulled = Enum.max(receive_pulled([]))
        assert_received {:closed, ^pulled}
        refute_received {:closed, _}

        assert pulled < length(chunks) - 5
        assert pulled * 100 >= byte_size(rest)
      end
    end

    test "is false by default: a header CRC mismatch has the bytes read as rest" do
      input = file_with_14_byte_header(fixture("Activity.fit"), 1234)
      chunks = chunked(input, 5)

      assert {{"Header CRC mismatch", rest}, []} = run(Decode.stream(counting_source(chunks)))
      pulled = Enum.max(receive_pulled([]))
      assert_received {:closed, ^pulled}
      refute_received {:closed, _}

      assert rest == binary_part(input, 0, pulled * 5)
      assert pulled < length(chunks)
    end

    test "is false by default: a file CRC mismatch has the CRC bytes and what was read after them as rest" do
      input = fixture("Activity.fit")
      bad = binary_part(input, 0, byte_size(input) - 1) <> <<0xFF>>
      crc_bytes = binary_part(bad, byte_size(bad) - 2, 2)

      assert {{"File CRC mismatch", rest}, [_ | _]} = run(Decode.stream(chunked(bad <> input, 7)))
      assert String.starts_with?(rest, crc_bytes)
      assert byte_size(rest) < byte_size(crc_bytes <> input)
    end

    test "true reads the source to its end, and rest equals the binary stream's" do
      for input <- [file_with_bad_first_record(), file_with_trailing_garbage()] do
        opts = [drain_on_error: true, verify_crc: false]
        chunks = chunked(input, 100)

        assert {{reason, rest}, records} = run(Decode.stream(counting_source(chunks), opts))
        assert Enum.max(receive_pulled([])) == length(chunks)

        assert {{^reason, ^rest}, ^records} = run(Decode.stream(input, opts))
      end
    end

    test "is accepted, and has no effect, on a binary" do
      input = fixture("Activity.fit")
      bad = file_with_bad_first_record()

      for value <- [true, false], data <- [input, bad], opts <- [[], [verify_crc: false]] do
        assert run(Decode.stream(data, [drain_on_error: value] ++ opts)) === run(Decode.stream(data, opts))
      end
    end

    test "raises ArgumentError when stream/2 is called with anything but a boolean" do
      for value <- [:yes, nil, 1, "true", [true]], data <- [fixture("Activity.fit"), [fixture("Activity.fit")]] do
        assert_raise ArgumentError, ~r/drain_on_error.*boolean.*#{Regex.escape(inspect(value))}/, fn ->
          Decode.stream(data, drain_on_error: value)
        end
      end
    end

    test "is rejected by decode/2 and decode!/2" do
      input = fixture("Activity.fit")

      assert_raise ArgumentError, ~r/drain_on_error/, fn -> Decode.decode(input, drain_on_error: true) end
      assert_raise ArgumentError, ~r/drain_on_error/, fn -> Decode.decode(input, drain_on_error: false) end
      assert_raise ArgumentError, ~r/drain_on_error/, fn -> Decode.decode!(input, drain_on_error: true) end
    end
  end

  describe "an error of a stream of chunks" do
    test "has a stacktrace in ExtFit.Decode, a DecodeError and an ArgumentError alike" do
      for stream <- [
            Decode.stream(chunked(file_with_bad_first_record(), 100), verify_crc: false),
            Decode.stream([fixture("Activity.fit"), 5])
          ] do
        stacktrace =
          try do
            Enum.to_list(stream)
          rescue
            _error in [ExtFit.DecodeError, ArgumentError] -> __STACKTRACE__
          end

        assert Enum.any?(stacktrace, &match?({Decode, _function, _arity, _location}, &1)), inspect(stacktrace)
      end
    end

    test "a processor raised keeps the stacktrace of the processor" do
      stream = Decode.stream(chunked(fixture("Activity.fit"), 50), processors: [RaiseOnLap])

      stacktrace =
        try do
          Enum.to_list(stream)
        rescue
          error in RuntimeError ->
            assert error.message == "processor failed"
            __STACKTRACE__
        end

      assert Enum.any?(stacktrace, &match?({RaiseOnLap, :process_record, _arity, _location}, &1)), inspect(stacktrace)
    end

    test "a source raised keeps the stacktrace of the source" do
      stream = Decode.stream(counting_source(chunked(fixture("Activity.fit"), 50), raise_after: 3))

      stacktrace =
        try do
          Enum.to_list(stream)
        rescue
          error in RuntimeError ->
            assert error.message == "source failed"
            __STACKTRACE__
        end

      assert Enum.any?(stacktrace, fn
               {__MODULE__, function, _arity, _location} ->
                 String.contains?(Atom.to_string(function), "counting_source")

               _frame ->
                 false
             end),
             inspect(stacktrace)
    end

    test "that a source's after-fun raising on halt cannot replace is the DecodeError, closed once" do
      stream =
        Decode.stream(counting_source(chunked(file_with_bad_first_record(), 100), raise_on_close: true),
          verify_crc: false
        )

      assert_raise ExtFit.DecodeError, fn -> Enum.to_list(stream) end
      assert_closed_after_last_pull()
    end

    test "that a source's after-fun raising on halt cannot replace is logged as a warning" do
      stream =
        Decode.stream(counting_source(chunked(file_with_bad_first_record(), 100), raise_on_close: true),
          verify_crc: false
        )

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert_raise ExtFit.DecodeError, fn -> Enum.to_list(stream) end
        end)

      assert log =~ "[warning]"
      assert log =~ "source close failed"
    end

    test "that a source's after-fun raising on halt cannot replace is the processor's, closed once" do
      stream =
        Decode.stream(counting_source(chunked(fixture("Activity.fit"), 50), raise_on_close: true),
          processors: [RaiseOnLap]
        )

      assert_raise RuntimeError, "processor failed", fn -> Enum.to_list(stream) end
      assert_closed_after_last_pull()
    end

    test "that a source's after-fun raising on halt cannot replace is the invalid chunk's, closed once" do
      chunks = chunked(fixture("Activity.fit"), 500) ++ [5]
      stream = Decode.stream(counting_source(chunks, raise_on_close: true))

      assert_raise ArgumentError, ~r/chunks of the input must be binaries, got: 5/, fn -> Enum.to_list(stream) end
      assert_closed_after_last_pull()
    end

    test "is the source's, when it raises while drain_on_error: true reads the rest, and it is closed once" do
      chunks = chunked(file_with_bad_first_record(), 100)
      stream = Decode.stream(counting_source(chunks, raise_after: 5), verify_crc: false, drain_on_error: true)

      assert_raise RuntimeError, "source failed", fn -> Enum.to_list(stream) end
      assert_closed_after_last_pull()
    end

    test "is the invalid chunk's, when it is reached while drain_on_error: true reads the rest, and the source is closed once" do
      chunks = chunked(file_with_bad_first_record(), 100) ++ [5]
      stream = Decode.stream(counting_source(chunks), verify_crc: false, drain_on_error: true)

      assert_raise ArgumentError, ~r/chunks of the input must be binaries, got: 5/, fn -> Enum.to_list(stream) end
      assert_closed_after_last_pull()
    end
  end

  describe "a CRC mismatch" do
    test "of the file is raised after its records and before its CRC record, with the CRC bytes as rest" do
      input = fixture("Activity.fit")
      bad = binary_part(input, 0, byte_size(input) - 1) <> <<0xFF>>
      crc_bytes = binary_part(bad, byte_size(bad) - 2, 2)

      assert {:ok, decoded} = Decode.decode(bad)
      records = Enum.drop(decoded, -1)
      assert %FitCrc{matched: false} = List.last(decoded)

      for size <- [1, 7, byte_size(bad)] do
        assert {{"File CRC mismatch", ^crc_bytes}, ^records} = run(Decode.stream(chunked(bad, size)))
      end
    end

    test "of the file has the rest of the input after the CRC bytes" do
      input = fixture("Activity.fit")
      bad = binary_part(input, 0, byte_size(input) - 1) <> <<0xFF>>
      crc_bytes = binary_part(bad, byte_size(bad) - 2, 2)
      expected_rest = crc_bytes <> input

      for size <- [1, 50, byte_size(bad), byte_size(bad) + 3] do
        assert {{"File CRC mismatch", ^expected_rest}, [_ | _]} =
                 run(Decode.stream(chunked(bad <> input, size), drain_on_error: true))
      end
    end

    test "of the file CRC stored as 0 is raised" do
      input = fixture("Activity.fit")
      bad = binary_part(input, 0, byte_size(input) - 2) <> <<0, 0>>

      assert {{"File CRC mismatch", <<0, 0>>}, [_ | _]} = run(Decode.stream(chunked(bad, 9)))
    end

    test "of the header is raised before the header" do
      input = file_with_14_byte_header(fixture("Activity.fit"), 1234)

      for size <- [1, 5, byte_size(input)] do
        assert {{"Header CRC mismatch", ^input}, []} = run(Decode.stream(chunked(input, size), drain_on_error: true))
      end
    end

    test "of the header has the rest of the input after the file" do
      input = file_with_14_byte_header(fixture("Activity.fit"), 1234)
      chained = input <> fixture("Activity.fit")

      assert {{"Header CRC mismatch", ^chained}, []} = run(Decode.stream(chunked(chained, 6), drain_on_error: true))
    end

    test "of the header is raised before the file CRC" do
      input = file_with_14_byte_header(fixture("Activity.fit"), 1234)
      bad = binary_part(input, 0, byte_size(input) - 1) <> <<0xFF>>

      assert {{"Header CRC mismatch", ^bad}, []} = run(Decode.stream(chunked(bad, 11), drain_on_error: true))
    end

    test "in the second file leaves the first file's records emitted" do
      good = fixture("Activity.fit")
      bad = binary_part(good, 0, byte_size(good) - 1) <> <<0xFF>>

      assert {:ok, decoded} = Decode.decode(good <> bad)
      expected = Enum.drop(decoded, -1)
      crc_bytes = binary_part(bad, byte_size(bad) - 2, 2)

      for size <- [1, 64, byte_size(good) + 5] do
        assert {{"File CRC mismatch", ^crc_bytes}, ^expected} = run(Decode.stream(chunked(good <> bad, size)))
      end
    end

    test "is not checked with verify_crc: false" do
      input = fixture("Activity.fit")
      bad = binary_part(input, 0, byte_size(input) - 1) <> <<0xFF>>
      bad_header = file_with_14_byte_header(input, 1234)

      for data <- [bad, bad_header] do
        assert {:ok, records} = Decode.decode(data, verify_crc: false)
        assert {:done, ^records} = run(Decode.stream(chunked(data, 13), verify_crc: false))
      end
    end

    test "is raised on a missing file CRC with the bytes that arrived" do
      input = fixture("Activity.fit")

      for cut <- [1, 2] do
        truncated = binary_part(input, 0, byte_size(input) - cut)
        assert {{"Mismatch to read fit CRC", rest}, [_ | _]} = run(Decode.stream(chunked(truncated, 4)))
        assert rest == binary_part(truncated, byte_size(truncated) - (2 - cut), 2 - cut)
      end
    end
  end

  describe "the input" do
    test "that is not enumerable raises ArgumentError when stream/2 is called" do
      assert_raise ArgumentError, ~r/binary or an enumerable of binaries/, fn -> Decode.stream(5) end

      assert_raise ArgumentError, ~r/binary or an enumerable of binaries/, fn ->
        Decode.stream(:atom, only: [:lap])
      end
    end

    test "with an element that is not a binary raises ArgumentError when it is consumed" do
      input = fixture("Activity.fit")

      stream = Decode.stream([input, 5])
      assert_raise ArgumentError, ~r/chunks of the input must be binaries, got: 5/, fn -> Enum.to_list(stream) end

      assert_raise ArgumentError, ~r/chunks of the input must be binaries/, fn ->
        Enum.to_list(Decode.stream([1, 2, 3]))
      end

      assert_raise ArgumentError, ~r/chunks of the input must be binaries/, fn ->
        Enum.to_list(Decode.stream([[input]]))
      end
    end

    test "raises ArgumentError instead of a decode error for an element after a bad file" do
      input = fixture("Activity.fit")
      bad = binary_part(input, 0, byte_size(input) - 1) <> <<0xFF>>

      assert_raise ArgumentError, ~r/chunks of the input must be binaries/, fn ->
        Enum.to_list(Decode.stream([bad, :atom], drain_on_error: true))
      end

      assert_raise ExtFit.DecodeError, fn -> Enum.to_list(Decode.stream([bad, :atom])) end
    end

    test "is read as the records are consumed" do
      input = fixture("Activity.fit")
      parent = self()

      source =
        Stream.map(chunked(input, 100), fn chunk ->
          send(parent, :pulled)
          chunk
        end)

      assert [_, _, _] = Enum.take(Decode.stream(source), 3)
      assert_received :pulled
      refute_received :pulled, "no chunk past the first needed ones is read"
    end

    test "is not read past the end of a file's body until its CRC is asked for" do
      good = fixture("Activity.fit")
      chunk_size = 100
      parent = self()

      source =
        (good <> good)
        |> chunked(chunk_size)
        |> Stream.with_index(1)
        |> Stream.map(fn {chunk, index} ->
          send(parent, {:pulled, index})
          chunk
        end)

      assert [_ | _] = source |> Decode.stream() |> Stream.take_while(&(not match?(%FitCrc{}, &1))) |> Enum.to_list()

      pulled = receive_pulled([])
      assert Enum.max(pulled) == ceil(byte_size(good) / chunk_size)
    end

    test "is closed when the consumer stops, when it is read to the end and when it raises" do
      input = fixture("Activity.fit")
      bad = binary_part(input, 0, byte_size(input) - 1) <> <<0xFF>>

      assert [_, _, _] = Enum.take(Decode.stream(tracked_source(chunked(input, 50))), 3)
      assert_received :opened
      assert_received :closed
      refute_received :closed

      assert {:done, [_ | _]} = run(Decode.stream(tracked_source(chunked(input, 50))))
      assert_received :closed
      refute_received :closed

      assert {{"File CRC mismatch", _rest}, _records} = run(Decode.stream(tracked_source(chunked(bad, 50))))
      assert_received :closed
      refute_received :closed

      assert_raise ArgumentError, fn -> Enum.to_list(Decode.stream(tracked_source([input, 5]))) end
      assert_received :closed
      refute_received :closed
    end

    test "is closed once, in the state of its last pull, when a processor raises" do
      stream = Decode.stream(counting_source(chunked(fixture("Activity.fit"), 50)), processors: [RaiseOnLap])

      assert_raise RuntimeError, "processor failed", fn -> Enum.to_list(stream) end
      assert_closed_after_last_pull()
    end

    test "is closed once, in the state of its last pull, when a processor throws" do
      stream = Decode.stream(counting_source(chunked(fixture("Activity.fit"), 50)), processors: [ThrowOnLap])

      assert catch_throw(Enum.to_list(stream)) == :processor_failed
      assert_closed_after_last_pull()
    end

    test "is closed once, in the state of its last pull, when a processor exits" do
      stream = Decode.stream(counting_source(chunked(fixture("Activity.fit"), 50)), processors: [ExitOnLap])

      assert catch_exit(Enum.to_list(stream)) == :processor_failed
      assert_closed_after_last_pull()
    end

    test "is closed once when it raises" do
      stream = Decode.stream(counting_source(chunked(fixture("Activity.fit"), 50), raise_after: 3))

      assert_raise RuntimeError, "source failed", fn -> Enum.to_list(stream) end
      assert_closed_after_last_pull()
    end

    test "is not opened until the stream is consumed" do
      stream = Decode.stream(tracked_source([fixture("Activity.fit")]))

      refute_received :opened
      assert [_ | _] = Enum.take(stream, 1)
      assert_received :opened
    end
  end

  defp tracked_source(chunks) do
    parent = self()

    Stream.resource(
      fn ->
        send(parent, :opened)
        chunks
      end,
      fn
        [] -> {:halt, []}
        [chunk | rest] -> {[chunk], rest}
      end,
      fn _chunks -> send(parent, :closed) end
    )
  end

  # Sends `{:pulled, n}` for its nth chunk and `{:closed, n}` from its after-fun, `n` being the pulls
  # counted in the state the after-fun got. It raises on its `:raise_after + 1`th pull, and from its
  # after-fun with `raise_on_close: true`.
  defp counting_source(chunks, opts \\ []) do
    parent = self()
    raise_after = opts[:raise_after]

    Stream.resource(
      fn -> {chunks, 0} end,
      fn
        {_chunks, ^raise_after} ->
          raise "source failed"

        {[], count} ->
          {:halt, {[], count}}

        {[chunk | rest], count} ->
          send(parent, {:pulled, count + 1})
          {[chunk], {rest, count + 1}}
      end,
      fn {_chunks, count} ->
        send(parent, {:closed, count})
        if opts[:raise_on_close], do: raise("source close failed")
      end
    )
  end

  defp assert_closed_after_last_pull do
    assert_received {:closed, closed_after}
    refute_received {:closed, _}
    assert closed_after == Enum.max(receive_pulled([]))
  end

  defp fixture(name), do: File.read!(Path.join(@files, name))

  # Activity.fit with a data message without a definition as its first record.
  defp file_with_bad_first_record do
    input = fixture("Activity.fit")
    <<header_size, _rest::binary>> = input
    <<header::binary-size(^header_size), _first, rest::binary>> = input

    header <> <<5>> <> rest
  end

  # Activity.fit, then bytes that are no header, spread over many chunks.
  defp file_with_trailing_garbage, do: fixture("Activity.fit") <> <<9>> <> :binary.copy(<<0>>, 2000)

  defp chunk_sizes(input) do
    sizes = if byte_size(input) <= @small_file, do: [1, 2, 3, 7, 64, 4096], else: [4096]
    sizes ++ [max(byte_size(input), 1)]
  end

  defp chunked(<<>>, _size), do: []
  defp chunked(binary, size) when byte_size(binary) <= size, do: [binary]

  defp chunked(binary, size) do
    <<chunk::binary-size(^size), rest::binary>> = binary
    [chunk | chunked(rest, size)]
  end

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

  # `{:done | {reason, rest}, records emitted before it}`
  defp run(stream) do
    parent = self()

    result =
      try do
        Enum.each(stream, &send(parent, {:record, &1}))
        :done
      rescue
        error in ExtFit.DecodeError -> {error.reason, error.rest}
      end

    {result, receive_records([])}
  end

  defp receive_pulled(indexes) do
    receive do
      {:pulled, index} -> receive_pulled([index | indexes])
    after
      0 -> indexes
    end
  end

  defp receive_records(records) do
    receive do
      {:record, record} -> receive_records([record | records])
    after
      0 -> Enum.reverse(records)
    end
  end
end

defmodule ExtFit.DecodeStreamChunkedFileTest do
  use ExUnit.Case, async: false

  alias ExtFit.Decode

  @fd_dir "/proc/self/fd"
  @path Path.join(ExtFit.Fixtures.dir(), "Activity.fit")

  if File.dir?(@fd_dir) do
    test "File.stream! is closed after the consumer takes a few records" do
      parent = self()

      stream =
        @path |> File.stream!(64) |> Decode.stream() |> Stream.each(fn _ -> send(parent, {:open, open_handles()}) end)

      assert [_, _, _] = Enum.take(stream, 3)
      assert_received {:open, 1}
      assert open_handles() == 0
    end

    test "File.stream! is closed after the stream is read to the end" do
      assert [_ | _] = @path |> File.stream!(64) |> Decode.stream() |> Enum.to_list()
      assert open_handles() == 0
    end

    test "File.stream! is closed after a raise" do
      path = Path.join(System.tmp_dir!(), "ext_fit_chunked_#{System.unique_integer([:positive])}.fit")
      File.write!(path, binary_part(File.read!(@path), 0, 500))

      try do
        assert_raise ExtFit.DecodeError, fn ->
          path |> File.stream!(64) |> Decode.stream(verify_crc: false) |> Enum.to_list()
        end

        assert open_handles(path) == 0
      after
        File.rm!(path)
      end
    end

    defp open_handles(path \\ @path) do
      @fd_dir
      |> File.ls!()
      |> Enum.count(fn fd -> File.read_link(Path.join(@fd_dir, fd)) == {:ok, path} end)
    end
  end
end
