defmodule ExtFit.Decode do
  @moduledoc """
  Decodes FIT file into a list of records. If binary data has multiple FIT files
  stiched together it will process them all.

  See `decode/2` for details, and `stream/2` to decode lazily.
  """

  import Bitwise

  alias ExtFit.Chunk
  alias ExtFit.CRC
  alias ExtFit.Field
  alias ExtFit.Processor
  alias ExtFit.Profile
  alias ExtFit.Record
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Record.FitHeader
  alias ExtFit.Types
  alias Types.FieldData

  require Logger

  @default_opts %{
    expand_components: true,
    verify_crc: true,
    processors: [
      Processor.DefaultProcessor,
      Processor.StandardUnitsProcessor
      # Processor.DebugProcessor
    ],
    only: nil
  }

  @stream_options [:only, :framing, :drain_on_error]
  @framing_kinds [:header, :definition, :crc]

  @doc "See `decode/2` for details. `decode!` raises an error in case decoding fails."
  def decode!(data, opts \\ []) do
    case decode(data, opts) do
      {:ok, records} ->
        records

      {:error, error, records, rest} when is_list(records) ->
        raise "Decoding failed. Parsed #{length(records)} records. Left #{byte_size(rest)} bytes to process. Error=#{inspect(error)}"
    end
  end

  @doc """
  Decodes FIT binary data.

  Each record is one of the following types:

    - `ExtFit.Record.FitHeader` - FIT file header
    - `ExtFit.Record.FitDefinition` - definition message
    - `ExtFit.Record.FitData` - data message
    - `ExtFit.Record.FitCrc` - CRC information encoded in the file

  Decode accepts the following options:

    - `expand_components` - (default: `true`) - whether to expand components into separate fields, also those of the
       subfield a field resolves to (`gear_change_data` of an `event`, for example)
    - `processors` - (default: `ExtFit.Processor.DefaultProcessor` and `ExtFit.Processor.StandardUnitsProcessor`) -
       list of processors to apply to each record
    - `verify_crc` - (default: `true`) - whether to compare the header and file CRCs with the ones computed
       from the data and set `:matched` on the CRC records. When `false`, `:matched` is always `nil`

  ## Errors

  Truncated or corrupt framing (a header, a definition or a data message cut short) returns
  `{:error, reason, records, rest}` instead of raising. In that tuple, `records` holds every record
  decoded before the failure, including the failing file's `ExtFit.Record.FitHeader` once it was
  read, and `rest` starts at the header byte of the failing record (or at the failing file's first
  byte when its header cannot be read) and runs to the end of the input, so
  `ExtFit.Encode.encode!(records) <> rest` rebuilds the input.

  ## Examples

      iex> alias ExtFit.Record.{FitHeader, FitDefinition, FitData}
      iex> alias ExtFit.Types.{FieldData, Field}
      iex> {:ok, records} = ExtFit.Decode.decode(File.read!("test/support/files/2023-06-04-garmin-955-running.fit"))
      iex> # Every FIT file starts with a FitHeader
      iex> %FitHeader{body_size: 409401} = hd(records)
      iex> # Then is followed by FileId definition and data
      iex> %FitData{
      ...>   def_mesg: %FitDefinition{mesg_type: %ExtFit.Profile.Messages.FileId{}},
      ...>   fields: [
      ...>     %FieldData{field: %Field{name: :serial_number}, value: 3442024736}
      ...>     | _rest_of_fields
      ...>   ]
      ...> } = Enum.at(records, 2)

  """
  @spec decode(binary(), keyword()) :: {:ok, [Record.t()]} | {:error, String.t(), [Record.t()], binary()}
  def decode(data, opts \\ []) when is_binary(data) and is_list(opts) do
    reject_stream_options!(opts)

    data
    |> new_cursor(build_options(@default_opts, opts))
    |> collect([])
  end

  @doc """
  Decodes FIT binary data lazily, as a stream of the records `decode/2` returns.

  Takes the same options as `decode/2`. Records are decoded as the stream is consumed, so a consumer
  can filter, stop early or reduce without building the list of all records:

      "my-file.fit"
      |> File.read!()
      |> ExtFit.Decode.stream()
      |> Stream.filter(&match?(%ExtFit.Record.FitData{def_mesg: %{mesg_type: %ExtFit.Profile.Messages.Record{}}}, &1))
      |> Enum.take(10)

  `data` is a FIT binary or an enumerable of binaries, the chunks of the input in any sizes. A file
  read with `File.stream!/2` is read chunk by chunk, not into memory whole (see `drain_on_error` below
  for what an error reads):

      "my-file.fit"
      |> File.stream!(65_536)
      |> ExtFit.Decode.stream(only: [:lap])
      |> Enum.to_list()

  Chunks are read as the stream is consumed, empty ones are skipped, and an element that is not a binary
  raises `ArgumentError` when it is reached. The source is closed when the stream ends, is stopped by the
  consumer or raises. Iodata is not accepted: `[1, 2, 3]` raises `ArgumentError`.

  A stream of a valid file yields the same records as `decode/2`, whatever the chunks. Where `decode/2` returns
  `{:error, reason, records, rest}` for a file whose CRCs match (or with `verify_crc: false`), the stream
  yields `records`, then raises `ExtFit.DecodeError` with the same `reason` and, for a binary or with
  `drain_on_error: true`, the same `rest`. A consumer that stops before that point never sees the error.

  ## Filters

  A stream takes two options `decode/2` does not, which raises `ArgumentError` when given either of them.
  A value that is not valid raises `ArgumentError` when `stream/2` is called, not when the stream is
  consumed.

    * `:only` is a list of message names (`:record`, `:lap`, ...). The stream yields only the data
      records of those messages, and does not decode the others, which is faster. A record it yields is
      equal to the same record of the unfiltered stream. Defaults to `nil`: every message, as when
      `:only` is left out. A message that is not in the profile has no name to list, so with `:only` it
      is always skipped.
    * `:framing` is a subset of `[:header, :definition, :crc]`, the kinds of non-data records the stream
      yields. Defaults to all three, or to `[]` when `:only` is given (not `nil`).

  `developer_data_id` and `field_description` are always read, so the developer fields of the messages
  kept are decoded, but they are yielded only when listed in `:only`. Processors do not run for the
  data messages the stream skips.

      ExtFit.Decode.stream(bin, only: [:lap, :session])

  ## CRC

  Unlike `decode/2`, which sets `:matched` on the CRC records, a stream of a binary refuses a file whose
  CRC does not match. While `verify_crc` is `true` (the default), the header and the file CRC of each
  file are checked before any of that file's records are yielded, and a mismatch raises `ExtFit.DecodeError`
  (reason `"Header CRC mismatch"` or `"File CRC mismatch"`) with the file's bytes as `rest`. A header
  CRC stored as 0 was not computed and is not checked, and the header CRC is checked first. A file
  whose CRC is cut off raises `"Mismatch to read fit CRC"` the same way, so with the default options a
  truncated file raises that reason before its first record, not the framing error `decode/2` returns.
  With a chain of files, the files before the failing one are yielded first.

  A stream of chunks checks the CRCs as the bytes arrive, so it cannot refuse a file before its first
  record. A header CRC mismatch raises before the header is yielded. A file CRC mismatch raises after
  the records of the file and before its `ExtFit.Record.FitCrc`, with the two CRC bytes and the rest of the
  input as `rest`. A file cut before its CRC raises the framing error `decode/2` returns, not
  `"Mismatch to read fit CRC"` before its first record. With `verify_crc: false`, and for files whose
  CRCs match, the records and the errors are the ones of the stream of the whole binary.

  ## `drain_on_error`

  A boolean, `false` by default, that decides what the `rest` of an `ExtFit.DecodeError` of a stream of
  chunks holds. By default `rest` holds only the undecoded bytes read so far, and the source is halted
  without reading further. With `drain_on_error: true` the source is read to its end first, so `rest`
  runs through the end of the input and, for the same error (with `verify_crc: false`, or a file whose CRCs
  match), equals the one of the stream of the whole binary, at the cost of reading what is left of the
  input into memory. While it drains, a later element that is not a binary, or a failure of the source,
  replaces the `ExtFit.DecodeError`. It applies to `ExtFit.DecodeError` only: an element that
  is not a binary, or a failure of the source or of a processor, is raised as it is. A binary is in memory
  whole and its `rest` is always complete, so the option has no effect on it; `decode/2` raises
  `ArgumentError` for it. Any other value than a boolean raises `ArgumentError` when `stream/2` is called.

  Pass `verify_crc: false` to skip the check and read files whatever their CRCs are. The stream then
  raises only on the errors `decode/2` returns.
  """
  @spec stream(binary() | Enumerable.t(binary()), keyword()) :: Enumerable.t(Record.t())
  def stream(data, opts \\ []) when is_list(opts) do
    {filters, decode_opts} = Keyword.split(opts, @stream_options)
    only = fetch_only!(filters)
    framing = fetch_framing!(filters, only)
    drain_on_error = fetch_drain_on_error!(filters)
    decode_opts = @default_opts |> build_options(decode_opts) |> Map.put(:only, only)

    stream_input(data, decode_opts, framing, drain_on_error)
  end

  defp stream_input(data, decode_opts, framing, _drain_on_error) when is_binary(data) do
    Stream.resource(
      fn -> new_cursor(data, decode_opts) end,
      &next_records(&1, framing),
      fn _cursor -> :ok end
    )
  end

  defp stream_input(source, decode_opts, framing, drain_on_error) do
    if Enumerable.impl_for(source) == nil do
      raise ArgumentError, "stream/2 takes a binary or an enumerable of binaries, got: #{inspect(source)}"
    end

    Stream.resource(
      fn -> start_chunked(source, decode_opts, drain_on_error) end,
      &next_chunked_records(&1, framing),
      &close_source/1
    )
  end

  # Chunked input
  #
  # The driver steps the same cursor as the binary input, over a window of the input that it first fills
  # from the source with the bytes the next step needs (the size rules below). A source that ends first
  # leaves the step what is there, so it returns the error the whole input would. A decode error has the
  # bytes read as its `rest`, plus the rest of the source with `drain_on_error`, and the file CRC is the
  # running CRC of the bytes consumed.
  #
  # `pending` is how many bytes of the file's body the source has yet to deliver. The driver is
  # `%{cursor, source, pending, crc, drain_on_error, failure}`.
  defp start_chunked(source, decode_opts, drain_on_error) do
    %{
      cursor: new_cursor(<<>>, decode_opts),
      source: open_source(source),
      pending: 0,
      crc: nil,
      drain_on_error: drain_on_error,
      failure: nil
    }
  end

  defp open_source(enumerable) do
    {:suspended, nil, continuation} =
      Enumerable.reduce(enumerable, {:suspend, nil}, fn chunk, _acc -> {:suspend, chunk} end)

    {:cont, continuation}
  end

  defp close_source(%{source: {:cont, continuation}}) do
    continuation.({:halt, nil})
    :ok
  end

  defp close_source(_acc), do: :ok

  # Halts the source, once, from its latest continuation, while a failure is being reported. What the
  # halt raises is logged and dropped, the failure being reported comes first.
  defp halt_source({:cont, continuation}) do
    continuation.({:halt, nil})
    :done
  catch
    kind, reason ->
      Logger.warning(
        "closing the source of a stream failed: " <> Exception.format_banner(kind, reason, __STACKTRACE__)
      )

      :done
  end

  defp halt_source(:done), do: :done

  # The next chunk of the source, which ends at `:done`. A chunk that is not a binary closes the source
  # and is thrown to `next_chunked_records/2`, and so is a failure of the source, which has cleaned up
  # after itself.
  defp pull(:done), do: :done

  defp pull({:cont, continuation}) do
    case resume(continuation) do
      {:suspended, chunk, continuation} when is_binary(chunk) ->
        {:chunk, chunk, {:cont, continuation}}

      {:suspended, element, continuation} ->
        halt_source({:cont, continuation})
        throw({__MODULE__, :invalid_chunk, element})

      {_done_or_halted, _acc} ->
        :done
    end
  end

  defp resume(continuation) do
    continuation.({:cont, nil})
  catch
    kind, reason -> throw({__MODULE__, :source_failed, {kind, reason, __STACKTRACE__}})
  end

  defp drain(source), do: source |> drain_chunks([]) |> IO.iodata_to_binary()

  defp drain_chunks(source, chunks) do
    case pull(source) do
      {:chunk, chunk, source} -> drain_chunks(source, [chunks, chunk])
      :done -> chunks
    end
  end

  # Appends chunks to `window` until it has the bytes `bytes_needed.(window)` or the source is done.
  defp fill(window, source, bytes_needed) do
    if byte_size(window) >= bytes_needed.(window) do
      {window, source}
    else
      case pull(source) do
        {:chunk, chunk, source} -> fill(window <> chunk, source, bytes_needed)
        :done -> {window, :done}
      end
    end
  end

  # A failure is raised on the call after the one that stored it. `Stream.resource` runs `after_fun` with
  # the accumulator the raising call started with, and that holds a source continuation the call has
  # since moved past. The failure is stored with `source: :done` (the source halted once, or dead), so
  # `close_source/1` does not halt it again. An exception built here is raised, for a stacktrace of this
  # call; what the source or a processor raised is reraised with its own stacktrace.
  defp next_chunked_records(%{failure: {:raise, exception}}, _framing), do: raise(exception)

  defp next_chunked_records(%{failure: {:reraise, kind, reason, stacktrace}}, _framing),
    do: :erlang.raise(kind, reason, stacktrace)

  defp next_chunked_records(acc, framing) do
    advance_chunked(acc, framing)
  catch
    {__MODULE__, :invalid_chunk, element} ->
      message = "the chunks of the input must be binaries, got: #{inspect(element)}"
      {[], fail(%{acc | source: :done}, {:raise, %ArgumentError{message: message}})}

    {__MODULE__, :source_failed, {kind, reason, stacktrace}} ->
      {[], fail(%{acc | source: :done}, {:reraise, kind, reason, stacktrace})}
  end

  # Stores the failure and halts the source, which is `:done` when it ended or failed.
  defp fail(acc, failure), do: %{acc | source: halt_source(acc.source), failure: failure}

  defp advance_chunked(acc, framing) do
    case chunked_step(acc) do
      {:record, record, acc} ->
        {if(yield?(record, framing), do: [record], else: []), acc}

      {:skipped, acc} ->
        advance_chunked(acc, framing)

      {:done, acc} ->
        {:halt, acc}

      {:error, reason, rest, %{drain_on_error: true} = acc} ->
        error = ExtFit.DecodeError.exception(reason: reason, rest: rest <> drain(acc.source))
        {[], fail(%{acc | source: :done}, {:raise, error})}

      {:error, reason, rest, acc} ->
        {[], fail(acc, {:raise, ExtFit.DecodeError.exception(reason: reason, rest: rest)})}

      {:raised, kind, reason, stacktrace, acc} ->
        {[], fail(acc, {:reraise, kind, reason, stacktrace})}
    end
  end

  defp chunked_step(%{cursor: {:header, window, state}} = acc) do
    {window, source} = fill(window, acc.source, &header_bytes_needed/1)
    acc = %{acc | source: source}

    with {:record, header, {:body, body, tail, state}} <- step_record({:header, window, %{state | fit_start: window}}),
         :ok <- check_header_crc(header) do
      crc = if state.opts.verify_crc, do: CRC.crc(binary_part(window, 0, header.header_size))
      acc = %{acc | cursor: {:body, body, tail, state}, pending: header.body_size - byte_size(body), crc: crc}
      {:record, header, acc}
    else
      {:error, reason, rest} -> {:error, reason, rest, acc}
      {:error, reason} -> {:error, reason, window, acc}
    end
  end

  defp chunked_step(%{cursor: {:body, body, tail, state}} = acc) do
    {body, tail, pending, source} = fill_body(body, tail, acc.pending, acc.source, state)
    acc = %{acc | source: source, pending: pending}

    case body do
      <<>> -> chunked_step(%{acc | cursor: {:crc, tail, state}})
      _body -> step_chunked_body(body, tail, state, acc)
    end
  end

  defp chunked_step(%{cursor: {:crc, window, state}} = acc) do
    {window, source} = fill(window, acc.source, fn _window -> 2 end)
    acc = %{acc | source: source}

    case read_fit_crc(window, state, fn -> acc.crc end) do
      {:ok, %FitCrc{matched: false}, _rest, _state} -> {:error, "File CRC mismatch", window, acc}
      {:ok, crc, rest, state} -> {:record, crc, %{acc | cursor: {:next_file, rest, state}}}
      {:error, reason, rest} -> {:error, reason, rest, acc}
    end
  end

  defp chunked_step(%{cursor: {:next_file, window, state}} = acc) do
    {window, source} = fill(window, acc.source, fn _window -> 1 end)
    acc = %{acc | source: source}

    case window do
      <<>> -> {:done, acc}
      _window -> chunked_step(%{acc | cursor: next_header(window, state)})
    end
  end

  # `body` is the part of the file's body that arrived: the bytes past it that a chunk brings go to `tail`.
  defp fill_body(body, tail, pending, source, state) do
    if pending == 0 or byte_size(body) >= record_bytes_needed(body, state) do
      {body, tail, pending, source}
    else
      case pull(source) do
        {:chunk, chunk, source} ->
          take = min(pending, byte_size(chunk))
          <<part::binary-size(^take), surplus::binary>> = chunk
          fill_body(body <> part, tail <> surplus, pending - take, source, state)

        :done ->
          {body, tail, pending, :done}
      end
    end
  end

  # The processors run in `step_record/1`, while `acc.source` is the latest continuation of the source. A
  # failure of theirs is returned with that `acc`, so the source is halted from where it stands.
  defp step_chunked_body(body, tail, state, acc) do
    case step_body_record(body, tail, state) do
      {:record, record, {:body, rest, _tail, state}} -> {:record, record, consume(acc, body, rest, tail, state)}
      {:skipped, {:body, rest, _tail, state}} -> {:skipped, consume(acc, body, rest, tail, state)}
      {:error, reason, rest} -> {:error, reason, rest, acc}
      {:raised, kind, reason, stacktrace} -> {:raised, kind, reason, stacktrace, acc}
    end
  end

  defp step_body_record(body, tail, state) do
    step_record({:body, body, tail, state})
  catch
    kind, reason -> {:raised, kind, reason, __STACKTRACE__}
  end

  # `rest` is what is left of `body` after a record was read.
  defp consume(acc, body, rest, tail, state) do
    crc = if state.opts.verify_crc, do: CRC.update(acc.crc, binary_part(body, 0, byte_size(body) - byte_size(rest)))
    %{acc | cursor: {:body, rest, tail, state}, crc: crc}
  end

  # The bytes of `body` `read_record/2` needs before it can tell a record from an error.
  defp record_bytes_needed(<<>>, _state), do: 1

  defp record_bytes_needed(<<header::binary-size(1), rest::binary>>, state) do
    case record_kind(header) do
      {:definition, record_header} ->
        1 + definition_bytes_needed(rest, record_header)

      {:data, record_header} ->
        case data_record_size(record_header.local_mesg_num, state) do
          {:ok, size} -> size
          # A missing definition needs no more bytes: `read_data_record/3` errors on the header byte alone.
          :missing -> 1
        end
    end
  end

  # `rest` follows the record header: the reserved byte, the architecture, the global message number and
  # the fields count, then the fields.
  defp definition_bytes_needed(<<_head::binary-size(4), fields_count, rest::binary>>, record_header) do
    {_status, size} = definition_size(rest, fields_count, record_header.is_developer_data)
    5 + size
  end

  defp definition_bytes_needed(_rest, _record_header), do: 5

  defp next_records(cursor, framing) do
    case verified_step(cursor) do
      {:record, record, cursor} -> {if(yield?(record, framing), do: [record], else: []), cursor}
      {:skipped, cursor} -> next_records(cursor, framing)
      :done -> {:halt, cursor}
      {:error, reason, rest} -> raise ExtFit.DecodeError, reason: reason, rest: rest
    end
  end

  defp reject_stream_options!(opts) do
    for option <- @stream_options, Keyword.has_key?(opts, option) do
      raise ArgumentError,
            "the #{inspect(option)} option is only available in ExtFit.Decode.stream/2: decode/2 reads the whole input " <>
              "and returns every record, so that `ExtFit.Encode.encode!(records) <> rest` rebuilds the input"
    end

    :ok
  end

  defp fetch_drain_on_error!(filters) do
    case Keyword.get(filters, :drain_on_error, false) do
      value when is_boolean(value) -> value
      other -> raise ArgumentError, "the :drain_on_error option takes a boolean, got: #{inspect(other)}"
    end
  end

  defp fetch_only!(filters) do
    case Keyword.get(filters, :only) do
      nil ->
        nil

      names when is_list(names) ->
        Enum.each(names, fn name ->
          if not is_atom(name) or match?({:error, _}, Profile.Messages.by_name(name)) do
            raise ArgumentError, "the :only option takes message names of the profile, got: #{inspect(name)}"
          end
        end)

        names

      other ->
        raise ArgumentError, "the :only option takes a list of message names, got: #{inspect(other)}"
    end
  end

  # The kinds of framing records the stream yields: all by default, none when `only` is given.
  defp fetch_framing!(filters, only) do
    case Keyword.fetch(filters, :framing) do
      :error ->
        if only, do: [], else: @framing_kinds

      {:ok, kinds} when is_list(kinds) ->
        Enum.each(kinds, fn kind ->
          if kind not in @framing_kinds do
            raise ArgumentError, "the :framing option takes #{inspect(@framing_kinds)}, got: #{inspect(kind)}"
          end
        end)

        kinds

      {:ok, other} ->
        raise ArgumentError, "the :framing option takes a list of #{inspect(@framing_kinds)}, got: #{inspect(other)}"
    end
  end

  defp yield?(%FitHeader{}, framing), do: :header in framing
  defp yield?(%FitDefinition{}, framing), do: :definition in framing
  defp yield?(%FitCrc{}, framing), do: :crc in framing
  defp yield?(%FitData{}, _framing), do: true

  # `step_record/1`, preceded for the first record of each file by the checks of its CRCs.
  defp verified_step({:header, data, state} = cursor) do
    with :ok <- verify_file_crcs(data, state), do: step_record(cursor)
  end

  defp verified_step({:next_file, data, state}) when data != <<>>, do: verified_step(next_header(data, state))
  defp verified_step(cursor), do: step_record(cursor)

  # The file starts at `data`. Errors carry the whole file as `rest`, like the header errors.
  defp verify_file_crcs(data, state) do
    if state.opts.verify_crc do
      case read_fit_header(data, state) do
        {:ok, header, rest, state} ->
          {_body, tail} = split_body(rest, header.body_size)

          with :ok <- check_header_crc(header),
               :ok <- check_file_crc(tail, state) do
            :ok
          else
            {:error, reason} -> {:error, reason, data}
          end

        {:error, _reason, _rest} = error ->
          error
      end
    else
      :ok
    end
  end

  defp check_header_crc(%FitHeader{crc: %FitCrc{matched: false}}), do: {:error, "Header CRC mismatch"}
  defp check_header_crc(%FitHeader{}), do: :ok

  defp check_file_crc(tail, state) do
    case read_fit_crc(tail, state) do
      {:ok, %FitCrc{matched: true}, _rest, _state} -> :ok
      {:ok, %FitCrc{matched: false}, _rest, _state} -> {:error, "File CRC mismatch"}
      {:error, reason, _rest} -> {:error, reason}
    end
  end

  defp collect(cursor, records) do
    case step_record(cursor) do
      {:record, record, cursor} -> collect(cursor, [record | records])
      :done -> {:ok, Enum.reverse(records)}
      {:error, reason, rest} -> {:error, reason, Enum.reverse(records), rest}
    end
  end

  # The decoder is a cursor over the input: each `step_record/1` reads one record and returns it with the
  # next cursor, or `{:skipped, cursor}` for a record `only` does not yield, which the caller steps
  # past. A cursor is the phase of the current file, the bytes the phase reads from, and the file's
  # state:
  #
  #     {:header, data, state}  -> {:body, body, tail, state} -> {:crc, tail, state}
  #           ^                                                        |
  #           +---- {:next_file, rest, state} <------------------------+
  #
  # `body` is the not yet read part of the file's body, `tail` the bytes after it. An error carries
  # the bytes the failing read started at, up to the end of the input.
  defp new_cursor(data, opts) do
    {chunk, opts} = Map.pop(opts, :chunk, %Chunk{})
    {:header, data, new_file_state(data, opts, chunk, true)}
  end

  defp new_file_state(data, opts, chunk, first_sub_file?) do
    %{
      opts: opts,
      first_sub_file?: first_sub_file?,
      fit_start: data,
      chunk: chunk,
      local_num_mapping: %{},
      accumulated_targets: %{},
      all_field_defs: %{},
      dev_field_defs: %{},
      accumulators: %{},
      compressed_last_timestamp: 0,
      hr_anchor_offset: 0,
      previous_fields: %{}
    }
  end

  defp step_record({:header, data, state}) do
    case read_fit_header(data, state) do
      {:ok, %FitHeader{body_size: body_size} = header, rest, state} ->
        {body, tail} = split_body(rest, body_size)
        {:record, header, {:body, body, tail, state}}

      {:error, reason, rest} ->
        {:error, reason, rest}
    end
  end

  defp step_record({:body, <<>>, tail, state}), do: step_record({:crc, tail, state})

  defp step_record({:body, body, tail, state}) do
    case read_record(body, state) do
      {:ok, record, body, state} -> {:record, record, {:body, body, tail, state}}
      {:skipped, body, state} -> {:skipped, {:body, body, tail, state}}
      {:error, reason, body_rest} -> {:error, reason, body_rest <> tail}
    end
  end

  defp step_record({:crc, data, state}) do
    case read_fit_crc(data, state) do
      {:ok, crc, rest, state} -> {:record, crc, {:next_file, rest, state}}
      {:error, reason, rest} -> {:error, reason, rest}
    end
  end

  defp step_record({:next_file, <<>>, _state}), do: :done

  defp step_record({:next_file, data, state}), do: step_record(next_header(data, state))

  defp next_header(data, state), do: {:header, data, new_file_state(data, state.opts, state.chunk, false)}

  defp build_options(default_opts, opts) do
    # TODO: validate options
    # TODO: add more options(skip chunks metadata, etc.), see README.md
    Map.merge(default_opts, Map.new(opts))
  end

  @min_header_size 12
  defguardp is_invalid_header_size(size) when size < @min_header_size or size == 13

  # > 12 byte header is considered legacy, using the 14 byte header is preferred
  # > Computing the CRC is optional when using a 14 byte file header
  # The header errors return the whole sub-file as `rest`: no header record was read.
  defp read_fit_header(data, state) do
    case header_bytes_needed(data) do
      needed when byte_size(data) >= needed -> parse_fit_header(data, state)
      @min_header_size -> {:error, "Not enough bytes for a FIT header", state.fit_start}
      needed -> {:error, "Not enough bytes for header size #{needed}", state.fit_start}
    end
  end

  # The bytes of `data` the header read needs before it can tell the header from an error: the 12 bytes
  # every header has, then the header size the first byte states. An invalid header size needs no more,
  # the read errors.
  defp header_bytes_needed(<<header_size, _::binary>> = data)
       when byte_size(data) >= @min_header_size and not is_invalid_header_size(header_size), do: header_size

  defp header_bytes_needed(_data), do: @min_header_size

  defp parse_fit_header(<<header_size, _::binary>>, state) when is_invalid_header_size(header_size) do
    {:error, "Invalid header size: #{header_size}", state.fit_start}
  end

  # The first sub-file stays lenient about its type frame.
  defp parse_fit_header(
         <<_::binary-size(8), type_frame::binary-size(4), _::binary>>,
         %{first_sub_file?: false} = state
       )
       when type_frame != ".FIT" do
    {:error, "Invalid type frame: #{inspect(type_frame)}", state.fit_start}
  end

  defp parse_fit_header(
         <<header_size, protocol_ver, profile_ver::unit(8)-size(2)-little-integer,
           body_size::unit(8)-size(4)-integer-little, type_frame::binary-size(4), rest::binary>>,
         state
       ) do
    header_left_size = header_size - 12

    {chunk, next_chunk} = Chunk.mark(state.chunk, header_size)

    header = %FitHeader{
      header_size: header_size,
      proto_ver: protocol_ver,
      profile_ver: profile_ver,
      body_size: body_size,
      type_frame: type_frame,
      __chunk__: chunk
    }

    if header_size not in [12, 14] do
      Logger.warning("Header is not valid size, still trying to decode: #{inspect(header)}")
    end

    <<header_left::binary-size(^header_left_size), rest::binary>> = rest

    header =
      case header_left do
        <<0, 0, extra::binary>> ->
          %{header | extra: extra}

        <<crc::integer-little-size(2)-unit(8), extra::binary>> ->
          matched = if state.opts.verify_crc, do: CRC.crc(binary_part(state.fit_start, 0, 12)) == crc
          %{header | crc: %FitCrc{crc: crc, matched: matched}, extra: extra}

        <<>> ->
          header
      end

    {:ok, header, rest, %{state | chunk: next_chunk}}
  end

  # `data` starts at the file's CRC bytes, so the CRC of the file is the one of its bytes before `data`.
  defp read_fit_crc(data, state) do
    read_fit_crc(data, state, fn ->
      CRC.crc(binary_part(state.fit_start, 0, byte_size(state.fit_start) - byte_size(data)))
    end)
  end

  # `file_crc` returns the CRC of the file's bytes before its CRC, and is called only to verify it.
  defp read_fit_crc(<<crc::integer-little-size(2)-unit(8), rest::binary>>, state, file_crc) do
    {chunk, next_chunk} = Chunk.mark(state.chunk, 2)

    matched = if state.opts.verify_crc, do: file_crc.() == crc

    {:ok, %FitCrc{crc: if(crc != 0, do: crc), matched: matched, __chunk__: chunk}, rest, %{state | chunk: next_chunk}}
  end

  defp read_fit_crc(rest, _state, _file_crc), do: {:error, "Mismatch to read fit CRC", rest}

  # handle gracefully truncated files
  defp split_body(data, body_size) when byte_size(data) < body_size, do: {data, <<>>}

  defp split_body(data, body_size) do
    <<body::binary-size(^body_size), tail::binary>> = data
    {body, tail}
  end

  # The kind of record a header byte starts, with the fields of its header.
  defp record_kind(
         <<0::1, definition?::1, dev_data_flag::1, reserved::1, local_mesg_num::integer-little-size(4)-unit(1)>>
       ) do
    record_header = %{
      is_developer_data: dev_data_flag == 1,
      local_mesg_num: local_mesg_num,
      reserved_bits: reserved * 0x10,
      time_offset: nil
    }

    {if(definition? == 1, do: :definition, else: :data), record_header}
  end

  # compressed header
  defp record_kind(<<1::1, local_mesg_num::2, time_offset::unit(1)-size(5)-integer>>) do
    {:data,
     %{
       is_developer_data: false,
       local_mesg_num: local_mesg_num,
       reserved_bits: 0,
       time_offset: time_offset
     }}
  end

  defp read_record(<<header::binary-size(1), rest::binary>> = data, state) do
    case_result =
      case record_kind(header) do
        {:definition, record_header} ->
          case read_def_mesg(rest, record_header, state) do
            {:ok, _def_mesg, _rest, _state} = result -> result
            {:error, reason} -> {:error, reason, data}
          end

        {:data, record_header} ->
          read_data_record(data, record_header, state)
      end

    case case_result do
      {:ok, record, rest, state} ->
        record = process_record(record, state)
        state = maybe_store_dev_field(record, state)

        if yielded?(record, state) do
          {record, state} = share_repeated_fields(record, state)

          {:ok, record, rest, state}
        else
          {:skipped, rest, state}
        end

      other ->
        other
    end
  end

  # The decision `decode_def_mesg/3` stored with the definition of the record's local message.
  defp yielded?(%FitData{local_mesg_num: num}, state) do
    {_all_field_defs, _fields_size, _timestamp_reads, yielded?} = Map.fetch!(state.all_field_defs, num)
    yielded?
  end

  defp yielded?(_record, _state), do: true

  # `data` starts at the record header byte, errors return it as the rest.
  defp read_data_record(<<_header, rest::binary>> = data, header, state) do
    case data_record_size(header.local_mesg_num, state) do
      {:ok, size} when byte_size(data) >= size ->
        def_mesg = Map.fetch!(state.local_num_mapping, header.local_mesg_num)

        {all_field_defs, _fields_size, timestamp_reads, _yielded?} =
          Map.fetch!(state.all_field_defs, header.local_mesg_num)

        if timestamp_reads do
          skip_data_mesg(rest, header, def_mesg, {size, timestamp_reads}, state)
        else
          read_data_mesg(rest, header, def_mesg, all_field_defs, state)
        end

      {:ok, _size} ->
        {:error, "Truncated data message, local mesg num: #{header.local_mesg_num}", data}

      :missing ->
        {:error, "Missing mesg num: #{header.local_mesg_num}", data}
    end
  end

  # The bytes of a data record of local message `local_num`: its header byte and the fields of its
  # definition, or `:missing` while no definition set the local message.
  defp data_record_size(local_num, state) do
    case state.all_field_defs do
      %{^local_num => {_all_field_defs, fields_size, _timestamp_reads, _yielded?}} -> {:ok, 1 + fields_size}
      _ -> :missing
    end
  end

  # Definition Messages: these define the upcoming data messages.
  # A definition message will define a local message type and associate it to a
  # specific FIT message, and then designate the byte alignment and field contents of the
  # upcoming data message.
  defp read_def_mesg(
         <<0::integer, architecture, _global_mesg_num::binary-size(2), fields_count, rest::binary>> = data,
         header,
         state
       )
       when architecture in [0, 1] do
    case definition_size(rest, fields_count, header.is_developer_data) do
      {:ok, size} when byte_size(rest) >= size -> decode_def_mesg(data, header, state)
      _ -> {:error, "couldn't read definition"}
    end
  end

  defp read_def_mesg(<<0::integer, architecture, _rest::binary>>, _header, _state) when architecture not in [0, 1] do
    {:error, "Invalid architecture: #{architecture}"}
  end

  defp read_def_mesg(<<reserved, _rest::binary>>, _header, _state) when reserved != 0 do
    {:error, "Invalid reserved byte: #{reserved}"}
  end

  defp read_def_mesg(_rest, _header, _state) do
    {:error, "couldn't read definition"}
  end

  # The bytes of a definition after its fields count. Every field definition is 3 bytes: the field
  # definitions, then for developer data the count of developer field definitions and those.
  # `{:incomplete, size}` when `rest` does not even reach the count of developer field definitions, with
  # the bytes it needs to.
  defp definition_size(_rest, fields_count, false), do: {:ok, fields_count * 3}

  defp definition_size(rest, fields_count, true) do
    fields_size = fields_count * 3

    case rest do
      <<_fields::binary-size(^fields_size), dev_fields_count, _dev_rest::binary>> ->
        {:ok, fields_size + 1 + dev_fields_count * 3}

      _ ->
        {:incomplete, fields_size + 1}
    end
  end

  defp decode_def_mesg(
         <<0::integer, architecture, global_mesg_num::binary-size(2), fields_count, rest::binary>> = data,
         header,
         state
       ) do
    endian =
      case architecture do
        0 -> :little
        1 -> :big
      end

    global_mesg_num = :binary.decode_unsigned(global_mesg_num, endian)

    # unknown types are expected and will be displayed as unknown in the end
    mesg_type =
      case Profile.Messages.by_num(global_mesg_num) do
        {:error, _} -> nil
        mesg_type -> mesg_type
      end

    {field_defs, rest} =
      0..fields_count
      |> Enum.take_while(&(&1 < fields_count))
      |> Enum.reduce({[], rest}, fn _, {fields, rest} ->
        <<num, size, base_type_byte, rest::binary>> = rest

        base_type = aligned_base_type(Types.base_type_by_num(base_type_byte &&& 0x1F), size)

        field = Profile.Messages.field_by_num(global_mesg_num, num)

        {[
           %Types.FieldDefinition{
             field: field,
             size: size,
             num: num,
             base_type: base_type,
             base_type_byte: base_type_byte
           }
           | fields
         ], rest}
      end)

    {dev_field_defs, rest, state} =
      if header.is_developer_data do
        <<fields_count, rest::binary>> = rest

        0..fields_count
        |> Enum.take_while(&(&1 < fields_count))
        |> Enum.reduce({[], rest, state}, fn _, {fields, rest, state} ->
          <<num, size, dev_data_index, rest::binary>> = rest

          {[dev_field_def(state, num, size, dev_data_index) | fields], rest, state}
        end)
      else
        {[], rest, state}
      end

    {chunk, next_chunk} = Chunk.mark(state.chunk, 1 + (byte_size(data) - byte_size(rest)))

    def_mesg = %FitDefinition{
      is_developer_data: header.is_developer_data,
      local_mesg_num: header.local_mesg_num,
      reserved_bits: header.reserved_bits,
      endian: endian,
      mesg_type: mesg_type,
      global_mesg_num: global_mesg_num,
      field_defs: Enum.reverse(field_defs),
      dev_field_defs: Enum.reverse(dev_field_defs),
      __chunk__: chunk
    }

    all_field_defs = def_mesg.field_defs ++ def_mesg.dev_field_defs
    fields_size = Enum.reduce(all_field_defs, 0, &(&1.size + &2))

    # With `only`, the data messages of other messages are not yielded. Developer data messages are always
    # decoded, whether yielded or not: the developer fields of later messages depend on them.
    only = state.opts.only
    yielded? = only == nil or Record.name(def_mesg) in only
    decoded? = yielded? or developer_data_mesg?(def_mesg)
    timestamp_reads = if decoded?, do: nil, else: timestamp_reads(all_field_defs)

    state =
      state
      |> put_in([:local_num_mapping, header.local_mesg_num], def_mesg)
      |> put_in([:accumulated_targets, header.local_mesg_num], accumulated_targets(def_mesg))
      |> put_in([:all_field_defs, header.local_mesg_num], {all_field_defs, fields_size, timestamp_reads, yielded?})
      |> Map.put(:chunk, next_chunk)

    {:ok, def_mesg, rest, state}
  end

  # A field whose size isn't a multiple of its base type's size is read as bytes, as in the FIT SDK
  # (Python decoder.py:229-233). Also the fallback for misaligned fields:
  #   https://github.com/polyvertex/fitdecode/issues/13
  #   https://github.com/dtcooper/python-fitparse/pull/116
  #   https://github.com/GoldenCheetah/GoldenCheetah/issues/3645
  defp aligned_base_type(base_type, size) do
    if rem(size, base_type.size) == 0, do: base_type, else: Types.base_type_byte()
  end

  # A developer field no field_description declared (its developer data index or its field number is
  # unknown) is an unknown field whose bytes are skipped, as in the FIT SDK (Python decoder.py
  # __lookup_developer_data_field returns None and the decoder reads past `size` bytes). The field is
  # looked up when the definition is read, so a field_description that arrives after the definition
  # does not apply to it (the SDK looks it up per data message).
  defp dev_field_def(state, num, size, dev_data_index) do
    field = get_in(state.dev_field_defs, [Access.key(dev_data_index, %{}), :fields, num])

    %Types.DevFieldDefinition{
      size: size,
      num: num,
      dev_data_index: dev_data_index,
      base_type: if(field, do: aligned_base_type(field.type, size), else: Types.base_type_byte()),
      field: field
    }
  end

  # A data message `only` doesn't list is not decoded: its bytes are skipped. Of everything decoding it
  # would do, only the state shared with other messages is kept up to date:
  #
  #   - the chunk, which every record advances
  #   - `compressed_last_timestamp`, set by a compressed timestamp header and by the timestamp field
  #   - developer data, see `decode_def_mesg/3`: those messages are decoded, not skipped
  #
  # An accumulator or the hr anchor offset is only read by messages of the same message type, which
  # `only` skips whole, and `previous_fields` only shares terms.
  #
  # Only a timestamp field (253) sets `compressed_last_timestamp`: no field 253 has components, and no
  # component targets it, see the SDK guard in test/ext_fit/profile_test.exs.
  #
  # `timestamp_reads` is nil when the messages are decoded, else the timestamp fields to read as
  # `{offset in the message, field definition}`.
  defp timestamp_reads(all_field_defs) do
    timestamp_num = Profile.Messages.field_num(:timestamp)

    {reads, _offset} =
      Enum.reduce(all_field_defs, {[], 0}, fn field_def, {reads, offset} ->
        # Only a shortcut: `read_field/3` returns nil for a field of no profile field as well.
        if field_def.num == timestamp_num and field_def.field != nil do
          {[{offset, field_def} | reads], offset + field_def.size}
        else
          {reads, offset + field_def.size}
        end
      end)

    Enum.reverse(reads)
  end

  defp developer_data_mesg?(%FitDefinition{global_mesg_num: num}) do
    num in [Profile.Types.mesg_num(:developer_data_id), Profile.Types.mesg_num(:field_description)]
  end

  defp skip_data_mesg(data, header, def_mesg, {record_size, timestamp_reads}, state) do
    state =
      if header.time_offset do
        %{state | compressed_last_timestamp: compressed_timestamp(header.time_offset, state)}
      else
        state
      end

    state =
      Enum.reduce(timestamp_reads, state, fn {offset, field_def}, state ->
        size = field_def.size
        <<_::binary-size(^offset), bin::binary-size(^size), _::binary>> = data

        put_compressed_last_timestamp(state, read_field_raw_value(bin, def_mesg.endian, field_def))
      end)

    fields_size = record_size - 1
    <<_::binary-size(^fields_size), rest::binary>> = data
    {_chunk, next_chunk} = Chunk.mark(state.chunk, record_size)

    {:skipped, rest, %{state | chunk: next_chunk}}
  end

  # A corrupted field definition can make the timestamp field an array: its last integer element anchors, as
  # for an accumulator. Anything else (invalid, a float base type) leaves the anchor as it is.
  defp put_compressed_last_timestamp(state, raw_value) do
    case seed_value(raw_value) do
      nil -> state
      timestamp -> %{state | compressed_last_timestamp: timestamp}
    end
  end

  defp compressed_timestamp(time_offset, state),
    do: apply_compressed_accumulation(time_offset, state.compressed_last_timestamp, 5)

  defp read_data_mesg(data, header, def_mesg, all_field_defs, state) do
    {base_fields, state} =
      case header.time_offset do
        nil ->
          {[], state}

        raw_value when is_number(raw_value) ->
          value = compressed_timestamp(raw_value, state)
          state = %{state | compressed_last_timestamp: value}
          field = Profile.Messages.field(:timestamp)

          field_data =
            %FieldData{
              value: value,
              raw_value: raw_value,
              field_def: nil,
              field: field,
              units: field.units
            }

          {
            [field_data],
            state
          }
      end

    {accumulated_targets, seed_first?} = Map.fetch!(state.accumulated_targets, header.local_mesg_num)

    {fields, rest, state} =
      if seed_first? do
        # A component accumulates into a field of this message: components expand once the whole message
        # is read, after every field read has seeded its accumulator (JS decoder.js:347-349 seeds while
        # reading, expanding after; Java Decode.java:941-975).
        {read_fields, rest, state} =
          Enum.reduce(all_field_defs, {[], data, state}, fn field_def, {read_fields, rest, state} ->
            {field_data, rest} = read_field_data(field_def, rest, def_mesg)
            state = seed_accumulator(field_data, read_fields, def_mesg, accumulated_targets, state)

            {[field_data | read_fields], rest, state}
          end)

        {fields, state} =
          read_fields
          |> Enum.reverse()
          |> Enum.reduce({[], state}, &expand_field_data(&1, def_mesg, &2))

        {fields, rest, state}
      else
        Enum.reduce(all_field_defs, {[], data, state}, fn field_def, {fields, rest, state} ->
          {field_data, rest} = read_field_data(field_def, rest, def_mesg)
          state = seed_accumulator(field_data, [], def_mesg, accumulated_targets, state)
          {fields, state} = expand_field_data(field_data, def_mesg, {fields, state})

          {fields, rest, state}
        end)
      end

    {fields, rest, state} =
      fields
      |> Enum.reverse()
      |> Enum.reduce({[], rest, state}, fn %FieldData{} = fd, {fields_data, rest, state} ->
        {field_data, state} = resolve_field_data(fd, def_mesg, state, fields)

        {fields_data, state} =
          expand_subfield_components(field_data, def_mesg, state, fields, [field_data | fields_data])

        {fields_data, rest, state}
      end)

    {fields, state} = anchor_hr_event_timestamps(base_fields, fields, def_mesg, state)
    all_fields = base_fields ++ Enum.reverse(fields)
    {chunk, next_chunk} = Chunk.mark(state.chunk, 1 + (byte_size(data) - byte_size(rest)))

    {:ok,
     %FitData{
       is_developer_data: header.is_developer_data,
       local_mesg_num: header.local_mesg_num,
       time_offset: header.time_offset,
       reserved_bits: header.reserved_bits,
       fields: Enum.map(all_fields, &process_field_data(&1, state)),
       def_mesg: def_mesg,
       __chunk__: chunk
     }, rest, %{state | chunk: next_chunk}}
  end

  # An hr event_timestamp is seconds since device power on. Like the FIT SDK (JS utils-hr-mesg.js:104-138,
  # Python hr_mesg_utils.py expand_heart_rates), an hr message with a timestamp anchors it: the timestamp
  # plus fractional_timestamp is the time of the message's event_timestamp, and every later event_timestamp
  # is that time plus its distance from the anchor's, until the next anchor. The SDK expands the hr
  # messages after the whole file is read, here a message is anchored as it is decoded, which gives the
  # same times because an anchor always comes before the messages it anchors.
  #
  # Differences from the SDK: without a direct event_timestamp in the anchor message the anchor is at 0,
  # an anchor with more than one event_timestamp element anchors on the first (the SDK raises "anchor HR
  # mesg must have 1 event_timestamp", utils-hr-mesg.js:110-115), and before any anchor the offset is 0
  # (the SDK raises). The SDK's roll-over of an event_timestamp below the anchor's is not mirrored.
  defp anchor_hr_event_timestamps(base_fields, fields, def_mesg, state) do
    if Record.name(def_mesg) == :hr do
      offset = hr_anchor_offset(base_fields ++ fields) || state.hr_anchor_offset

      {Enum.map(fields, &shift_event_timestamp(&1, offset)), %{state | hr_anchor_offset: offset}}
    else
      {fields, state}
    end
  end

  # The anchor's time minus its event_timestamp, nil when the message has no timestamp.
  defp hr_anchor_offset(fields) do
    case Enum.find(fields, &(Field.name(&1) == :timestamp and is_number(&1.value))) do
      nil ->
        nil

      %FieldData{value: timestamp} ->
        fraction =
          Enum.find_value(fields, 0, &((Field.name(&1) == :fractional_timestamp and is_number(&1.value)) && &1.value))

        timestamp + fraction - anchor_event_timestamp(fields)
    end
  end

  # The event_timestamp read directly (an array's first element), not one expanded from event_timestamp_12.
  defp anchor_event_timestamp(fields) do
    case Enum.find(fields, &match?(%{field_def: %{field: %{name: :event_timestamp}}}, &1)) do
      %FieldData{value: [first | _]} when is_number(first) -> first
      _ -> 0
    end
  end

  defp shift_event_timestamp(%FieldData{value: value} = field_data, offset) do
    if Field.name(field_data) == :event_timestamp do
      %{field_data | value: shift_values(value, offset)}
    else
      field_data
    end
  end

  defp shift_values(values, offset) when is_list(values), do: Enum.map(values, &shift_values(&1, offset))
  defp shift_values(value, offset) when is_number(value), do: value + offset
  defp shift_values(value, _offset), do: value

  @unsigned_types ~w(enum uint8 uint8z byte uint16 uint32 uint64 uint16z uint32z uint64z)a
  @signed_types ~w(sint8 sint16 sint32 sint64)a
  @float_types ~w(float32 float64)a

  defp read_field_data(field_def, rest, def_mesg) do
    size = field_def.size
    <<bin::binary-size(^size), rest::binary>> = rest
    raw_value = read_field(bin, def_mesg.endian, field_def)

    field_data = %FieldData{
      field_def: field_def,
      field: field_def.field,
      raw_value: invalid_to_nil(raw_value),
      bytes: bin
    }

    {field_data, rest}
  end

  defp expand_field_data(%FieldData{field_def: field_def} = field_data, def_mesg, {fields, state}) do
    fields = [field_data | fields]

    if state.opts.expand_components do
      unroll_components_into_fields(
        field_def.field,
        component_source_bin(field_data, def_mesg),
        def_mesg,
        state,
        fields
      )
    else
      {fields, state}
    end
  end

  # The bytes a field's components are read from: none when the field is invalid.
  defp component_source_bin(%FieldData{raw_value: nil}, _def_mesg), do: <<>>

  defp component_source_bin(%FieldData{field_def: field_def, bytes: bin}, %FitDefinition{endian: :big}),
    do: swap_element_bytes(bin, field_def.base_type.size)

  defp component_source_bin(%FieldData{bytes: bin}, _def_mesg), do: bin

  # A resolved subfield with components expands them, from the field's own bytes and with the
  # subfield's own profile, after the field itself and in component order. `resolved` is the reversed
  # list of resolved fields so far, already holding `field_data`. A subfield component accumulating
  # into a field is not supported (none in the profile).
  #
  # `bytes` is nil for a field a component expanded into (data16 expands into data): when that one
  # resolves to a subfield its components are not expanded again, as in the SDK, which only
  # subfield-expands fields read directly from the file (JS decoder.js:510-542, Python decoder.py:535-567).
  # The clause head's `components: [_ | _]` only skips subfields without components early.
  defp expand_subfield_components(
         %FieldData{field: %Types.Subfield{components: [_ | _]} = subfield, bytes: bytes} = field_data,
         def_mesg,
         state,
         fields,
         resolved
       )
       when is_binary(bytes) do
    if state.opts.expand_components do
      # A data defined shorter than the subfield's type (size 1 or 2 instead of 4) yields nil for the
      # components past its bits; the SDK reads the subfield's full type width (JS decoder.js:569
      # BitStream(rawFieldValue, baseType)). The base-component path behaves the same way.
      {expanded, state} =
        unroll_components_into_fields(subfield, component_source_bin(field_data, def_mesg), def_mesg, state, [])

      expanded
      |> Enum.reverse()
      |> Enum.reduce({resolved, state}, fn %FieldData{} = fd, {resolved, state} ->
        {fd, state} = resolve_field_data(fd, def_mesg, state, fields)

        {[fd | resolved], state}
      end)
    else
      {resolved, state}
    end
  end

  defp expand_subfield_components(_field_data, _def_mesg, state, _fields, resolved), do: {resolved, state}

  # A field a component accumulates into seeds that accumulator with its own value when read directly,
  # keyed by message and field number (JS decoder.js:347-349, 714-731; Java Decode.java:942-955).
  # Arrays seed each element in turn, so the last one wins. The SDK seeds an invalid value or element as
  # 0 (JS: null / scale); we skip invalid (nil) ones, so the last valid element wins and an invalid
  # field doesn't seed. Only integers seed: Java seeds a field declared with a float base type as its
  # long value (Decode.java:944), we leave the accumulator as it is.
  #
  # For each component accumulating into this field from a valid field read earlier in the message, the
  # value is converted to the component's units (JS decoder.js:724-727: value / scale - offset, plus the
  # component's offset, times its scale) and truncated (Java Decode.java:944-953, the source of the
  # truncation; JS doesn't truncate). An invalid containing field isn't added to the message in Java
  # (Decode.java:957 and FieldBase.java:1245); JS adds it. Without one, the raw value seeds.
  defp seed_accumulator(
         %FieldData{field: %Types.Field{num: num} = field, raw_value: raw_value},
         read_fields,
         def_mesg,
         accumulated_targets,
         state
       ) do
    # Perf guard: the membership check keeps a field no component accumulates into off the seed
    # computation. Seeding such a key would be harmless.
    with true <- :lists.member(num, accumulated_targets),
         seed when seed != nil <- seed_value(raw_value) do
      seed =
        for %FieldData{field: read_field, raw_value: read_value} <- read_fields,
            read_value != nil,
            %{num: ^num, is_accumulated: true} = cmp <- get_components(read_field),
            reduce: seed do
          seed -> trunc((seed / (field.scale || 1) - (field.offset || 0) + (cmp.offset || 0)) * (cmp.scale || 1))
        end

      mesg_accumulators = Map.get(state.accumulators, def_mesg.global_mesg_num, %{})
      accumulators = Map.put(state.accumulators, def_mesg.global_mesg_num, Map.put(mesg_accumulators, num, seed))

      %{state | accumulators: accumulators}
    else
      _ -> state
    end
  end

  defp seed_accumulator(_field_data, _read_fields, _def_mesg, _accumulated_targets, state), do: state

  defp seed_value(raw_value) when is_integer(raw_value), do: raw_value
  defp seed_value(raw_value) when is_list(raw_value), do: raw_value |> Enum.filter(&is_integer/1) |> List.last()
  defp seed_value(_raw_value), do: nil

  # Computed once per definition: the numbers of its fields that a component accumulates into, and
  # whether one of its own fields holds such a component (so seeding must precede expansion).
  defp accumulated_targets(%FitDefinition{global_mesg_num: mesg_num, field_defs: field_defs}) do
    targets =
      for %{field: %Types.Field{num: num}} <- field_defs, Profile.Messages.accumulated_field?(mesg_num, num), do: num

    seed_first? =
      Enum.any?(field_defs, fn %{field: field} ->
        Enum.any?(get_components(field), &(&1.is_accumulated == true and &1.num in targets))
      end)

    {targets, seed_first?}
  end

  # Component bits are read from little-endian elements, so a big-endian field swaps the bytes inside
  # each element and keeps the element order and length (Java Decode.java FlipFieldDataByteOrder).
  defp swap_element_bytes(bin, 1), do: bin

  defp swap_element_bytes(bin, size) do
    for <<element::unit(8)-size(^size)-big <- bin>>, into: <<>>, do: <<element::unit(8)-size(size)-little>>
  end

  defp unroll_components_into_fields(field, bin, def_mesg, state, fields, parent_cmp \\ nil) do
    field
    |> get_components()
    |> Enum.reduce({fields, state}, fn %Types.ComponentField{} = cmp, {fields, state} ->
      cmp_raw_value = extract_component(bin, cmp.bits, cmp.bit_offset)
      cmp_field = Profile.Messages.field_by_num(def_mesg.global_mesg_num, cmp.num)

      {cmp_raw_value, state} =
        if cmp_raw_value != :invalid && cmp.is_accumulated do
          mesg_accumulators = Map.get(state.accumulators, def_mesg.global_mesg_num, %{})
          accumulation_value = Map.get(mesg_accumulators, cmp.num, 0)

          new_cmp_raw_value = apply_compressed_accumulation(cmp_raw_value, accumulation_value, cmp.bits)
          mesg_accumulators = Map.put(mesg_accumulators, cmp.num, new_cmp_raw_value)
          accumulators = Map.put(state.accumulators, def_mesg.global_mesg_num, mesg_accumulators)

          {new_cmp_raw_value, %{state | accumulators: accumulators}}
        else
          {cmp_raw_value, state}
        end

      cmp_raw_value = if invalid_component?(cmp_raw_value, cmp, cmp_field), do: :invalid, else: cmp_raw_value

      source_cmp = parent_cmp || cmp
      cmp_field = %{cmp_field | offset: source_cmp.offset, scale: source_cmp.scale}

      # A nested component reads the (accumulated) component value, like the FIT SDK
      # (Java Decode.java expandComponents, JS decoder.js #expandComponents).
      cmp_bin = if cmp_raw_value == :invalid, do: <<>>, else: <<cmp_raw_value::little-64>>
      {fields, state} = unroll_components_into_fields(cmp_field, cmp_bin, def_mesg, state, fields, source_cmp)

      if Field.name(field) == :event_timestamp_12 && cmp_raw_value == :invalid do
        {fields, state}
      else
        {[
           %FieldData{
             field_def: field,
             field: cmp_field,
             parent_field: source_cmp,
             raw_value: if(cmp_raw_value == :invalid, do: nil, else: cmp_raw_value)
           }
           | fields
         ], state}
      end
    end)
  end

  # A component whose value, converted back to the target field's raw value (with the target's own
  # profile scale and offset), equals the target base type's invalid value is invalid, like in the FIT
  # JS (decoder.js:580, 597-604) and Python (decoder.py:494, 512-516) SDKs. Garmin's Java FitCSVTool
  # differs: it prints the raw value (a gear change's `front_gear` 0 as 0).
  defp invalid_component?(:invalid, _cmp, _target), do: true

  defp invalid_component?(raw_value, cmp, target) do
    value = raw_value / (cmp.scale || 1) - (cmp.offset || 0)

    (value + (target.offset || 0)) * (target.scale || 1) == Field.base_type(target).invalid
  end

  defp resolve_field_data(
         %FieldData{field: field, raw_value: raw_value, value: value} = fd,
         %FitDefinition{endian: endian},
         state,
         fields
       ) do
    if field do
      {field, parent_field} = resolve_subfield(field, fields, endian)

      value =
        cond do
          !!value ->
            value

          !!raw_value ->
            apply_scale_offset(raw_value, field)

          true ->
            nil
        end

      state =
        if fd.field_def && fd.field_def.num == Profile.Messages.field_num(:timestamp) do
          put_compressed_last_timestamp(state, raw_value)
        else
          state
        end

      field_data = %{
        fd
        | value: value,
          field: field,
          units: field.units,
          parent_field: fd.parent_field || parent_field
      }

      {field_data, state}
    else
      {fd, state}
    end
  end

  # The `:raw_value` of the `ExtFit.Types.FieldData` decoded from `bin` with `field_def`
  # (a `FieldDefinition` or `DevFieldDefinition`) and the definition's `endian`: `nil` for
  # an undeclared developer field or an invalid value. A field without a profile definition is read
  # by its base type alone, as one element or an array of the elements `bin` holds.
  @doc false
  @spec read_field_raw_value(binary(), :little | :big, struct()) :: term()
  def read_field_raw_value(bin, endian, field_def) do
    invalid_to_nil(read_field(bin, endian, field_def))
  end

  defp invalid_to_nil(:invalid), do: nil
  defp invalid_to_nil(value), do: value

  # A developer field no field_description declared stays unread, see `dev_field_def/4`.
  defp read_field(_bin, _endian, %Types.DevFieldDefinition{field: nil}), do: nil
  defp read_field(bin, endian, field_def), do: read_value(bin, endian, field_def)

  defp read_value(bin, _endian, %{base_type: %{name: :string}}) do
    case read_string(bin) do
      "" -> :invalid
      string -> string
    end
  end

  # No bytes, so not one element of any base type.
  defp read_value(<<>>, _endian, _field_def), do: :invalid

  defp read_value(bin, endian, %{field: field, base_type: %{size: size, name: name, invalid: invalid}}) do
    values = div(byte_size(bin), size)

    case profile_array(field) || values do
      true ->
        read_values_array(bin, invalid, endian, name, size)

      1 ->
        read_single_value(bin, invalid, endian, name, size)

      n when is_integer(n) and n > 1 ->
        read_values_array(bin, invalid, endian, name, size)
    end
  end

  defp profile_array(nil), do: nil
  defp profile_array(field), do: Map.get(field, :array)

  # One slot per element, as in the FIT SDKs (JS stream.js readValue, Python decoder.py): an array is
  # invalid when every element is, a byte array keeps all its bytes, any other array has nil in the
  # slot of an invalid element.
  defp read_values_array(bin, invalid, endian, name, size) do
    values = for <<v::binary-size(^size) <- bin>>, do: read_single_value(v, invalid, endian, name, size)

    cond do
      Enum.all?(values, &(&1 == :invalid)) -> :invalid
      name == :byte -> :binary.bin_to_list(bin)
      true -> Enum.map(values, &if(&1 == :invalid, do: nil, else: &1))
    end
  end

  defp read_single_value(v, invalid, endian, name, size) do
    # A signed integer or float that doesn't match is `:invalid`: not `size` bytes, or a float bit
    # pattern that is NaN or infinity (Erlang doesn't bind those to a float).
    value =
      case {endian, name} do
        {_, name} when name in @unsigned_types ->
          :binary.decode_unsigned(v, endian)

        {:big, name} when name in @signed_types ->
          case v do
            <<value::unit(8)-size(^size)-big-integer-signed>> -> value
            _ -> :invalid
          end

        {:little, name} when name in @signed_types ->
          case v do
            <<value::unit(8)-size(^size)-little-integer-signed>> -> value
            _ -> :invalid
          end

        {:big, name} when name in @float_types ->
          case v do
            <<value::unit(8)-size(^size)-big-float>> -> value
            _ -> :invalid
          end

        {:little, name} when name in @float_types ->
          case v do
            <<value::unit(8)-size(^size)-little-float>> -> value
            _ -> :invalid
          end
      end

    case value do
      ^invalid -> :invalid
      value -> value
    end
  end

  defp resolve_subfield(%Types.Subfield{} = sf, _values, _endian), do: {sf, nil}
  defp resolve_subfield(%Types.DevField{} = df, _values, _endian), do: {df, nil}

  defp resolve_subfield(field, values, endian) do
    resolve_in_subfields(field.subfields, field, values, endian) || {field, nil}
  end

  defp resolve_in_subfields([], _, _, _), do: nil

  defp resolve_in_subfields([subfield | subfields], field, values, endian) do
    resolve_in_ref_fields(subfield.ref_fields, subfield, field, values, endian) ||
      resolve_in_subfields(subfields, field, values, endian)
  end

  defp resolve_in_ref_fields([], _, _, _, _), do: nil

  defp resolve_in_ref_fields([reffield | reffields], %Types.Subfield{} = subfield, field, values, endian) do
    match =
      Enum.find(values, fn
        %FieldData{field: %Types.DevField{}} ->
          false

        %FieldData{field: %{num: num}, raw_value: raw_value} ->
          num == reffield.num && reffield.raw_value == raw_value

        %FieldData{field: nil} ->
          false
      end)

    if match do
      {subfield, field}
    else
      resolve_in_ref_fields(reffields, subfield, field, values, endian)
    end
  end

  # The bytes up to the first NUL. Invalid UTF-8 bytes are dropped, as the Java SDK's FieldBase.read does
  # (its UTF-8 decoder uses CodingErrorAction.IGNORE); `FieldData.bytes` keeps them.
  defp read_string(bin) do
    string =
      case :binary.match(bin, <<0>>) do
        {nul, 1} -> binary_part(bin, 0, nul)
        :nomatch -> bin
      end

    if String.valid?(string), do: string, else: drop_invalid_utf8(string, <<>>)
  end

  defp drop_invalid_utf8(<<>>, acc), do: acc
  defp drop_invalid_utf8(<<c::utf8, rest::binary>>, acc), do: drop_invalid_utf8(rest, <<acc::binary, c::utf8>>)
  defp drop_invalid_utf8(<<_invalid, rest::binary>>, acc), do: drop_invalid_utf8(rest, acc)

  # From spec:
  # Scaling and offset defined in Profile.xlsx for the native data
  # fields shall not be applied to the developer data field.
  # Instead, the developer data field shall be logged with full precision
  # and resolution using the appropriate base data type.
  defp apply_scale_offset(value, %Types.DevField{}), do: value
  defp apply_scale_offset(value, _params) when is_bitstring(value), do: value

  defp apply_scale_offset(values, %{offset: offset, scale: scale}) when is_list(values) do
    Enum.map(values, &apply_scale_offset_to_value(&1, offset, scale))
  end

  defp apply_scale_offset(value, %{offset: offset, scale: scale}) do
    apply_scale_offset_to_value(value, offset, scale)
  end

  defp apply_scale_offset_to_value(value, offset, scale) do
    value = if(value && scale, do: 1.0 * value / scale, else: value)
    if(value && offset, do: value - offset, else: value)
  end

  @dev_field_names ~w(developer_data_index field_definition_number fit_base_type_id field_name units native_field_num)a
  defp maybe_store_dev_field(%FitData{fields: _fields, def_mesg: %{mesg_type: %{num: num}}} = mesg, state) do
    cond do
      num == Profile.Types.mesg_num(:developer_data_id) ->
        dev_data_index =
          mesg
          |> get_data_mesg_field(:developer_data_index)
          |> case do
            %{value: value} -> value
            _ -> nil
          end

        application_id =
          mesg
          |> get_data_mesg_field(:application_id)
          |> case do
            %{value: value} -> value
            _ -> nil
          end

        upsert_dev_field(state, dev_data_index, %{application_id: application_id}, true)

      num == Profile.Types.mesg_num(:field_description) ->
        desc =
          Enum.reduce(@dev_field_names, %{}, fn name, desc ->
            value = Map.get(get_data_mesg_field(mesg, name) || %{}, :value)
            Map.put(desc, name, value)
          end)

        upsert_dev_field(state, desc.developer_data_index, %{
          fields: %{
            desc.field_definition_number => %Types.DevField{
              dev_data_index: desc.developer_data_index,
              name: desc.field_name,
              num: desc.field_definition_number,
              units: desc.units,
              native_field_num: desc.native_field_num,
              type: Types.base_type_by_id(desc.fit_base_type_id)
            }
          }
        })

      true ->
        state
    end
  end

  # unknown data mesg
  defp maybe_store_dev_field(%FitData{def_mesg: %{mesg_type: nil}}, state), do: state
  defp maybe_store_dev_field(%FitDefinition{}, state), do: state

  defp get_data_mesg_field(%FitData{fields: fields}, match) do
    Enum.find(fields, fn
      %{field: %{name: name}} -> name == match
      _ -> false
    end)
  end

  defp get_components(nil), do: []
  defp get_components(%{components: components}), do: components
  defp get_components(%Types.DevField{}), do: []

  defp upsert_dev_field(state, dev_data_index, params), do: upsert_dev_field(state, dev_data_index, params, false)

  defp upsert_dev_field(state, dev_data_index, params, overwrite) do
    existing_data = if(!overwrite, do: Map.get(state.dev_field_defs, dev_data_index)) || %{fields: %{}}

    data =
      existing_data
      |> Map.put(:dev_data_index, dev_data_index)
      |> Map.merge(params)
      |> Map.put(:fields, Map.merge(existing_data.fields, Map.get(params, :fields, %{})))

    put_in(state, [:dev_field_defs, dev_data_index], data)
  end

  # Extracts the `bits`-wide little-endian bit field at bit `offset` of `input`; bits past the end
  # of `input` read as 0. Public only so the tests can compare it with a bit-by-bit reference.
  @doc false
  @spec extract_component(binary(), pos_integer(), non_neg_integer()) :: non_neg_integer() | :invalid
  def extract_component(input, bits, offset) when is_number(bits) and bits > 0 do
    skipped_bytes = div(offset, 8)

    if skipped_bytes >= byte_size(input) do
      :invalid
    else
      shift = rem(offset, 8)
      needed_bytes = min(div(shift + bits + 7, 8), byte_size(input) - skipped_bytes)

      value = :binary.decode_unsigned(binary_part(input, skipped_bytes, needed_bytes), :little)

      value >>> shift &&& (1 <<< bits) - 1
    end
  end

  defp apply_compressed_accumulation(raw_value, accumulation, nbits) do
    max_value = 1 <<< nbits
    max_mask = max_value - 1
    base_value = raw_value + (accumulation &&& bnot(max_mask))

    if raw_value < (accumulation &&& max_mask) do
      base_value + max_value
    else
      base_value
    end
  end

  # A field equal to the one at its position in the previous data message of the same local message reuses
  # that term, so the records share it to save memory. The sharing is lost when the result is copied to
  # another process or into ETS.
  defp share_repeated_fields(%FitData{fields: fields, local_mesg_num: num} = record, state) do
    fields = share_fields(fields, Map.get(state.previous_fields, num, []))
    {%{record | fields: fields}, put_in(state.previous_fields[num], fields)}
  end

  defp share_repeated_fields(record, state), do: {record, state}

  defp share_fields([field | fields], [previous | previous_fields]) when field === previous,
    do: [previous | share_fields(fields, previous_fields)]

  defp share_fields([field | fields], [_ | previous_fields]), do: [field | share_fields(fields, previous_fields)]
  defp share_fields(fields, []), do: fields
  defp share_fields([], _previous_fields), do: []

  defp process_record(record, %{opts: %{processors: processors}}) do
    Enum.reduce(processors, record, & &1.process_record(&2))
  end

  defp process_field_data(field_data, %{opts: %{processors: processors}}) do
    Enum.reduce(processors, field_data, & &1.process_field_data(&2))
  end
end
