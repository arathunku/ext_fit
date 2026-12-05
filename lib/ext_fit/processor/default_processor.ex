defmodule ExtFit.Processor.DefaultProcessor do
  @moduledoc """

  Converts some of FIT types into more useful and standard units.

  * Garmin "timestamps" into Elixir DateTime
  * Garmin "local_timestamps" into Elixir NaiveDateTime

  Enabled by default.
  """

  @behaviour ExtFit.Processor

  alias ExtFit.Field
  alias ExtFit.Record.FitData
  alias ExtFit.Types.BaseType
  alias ExtFit.Types.FieldData
  alias ExtFit.Types.FieldType

  # Datetimes (uint32) represent seconds since this ``FIT_UTC_REFERENCE``
  # (unix timestamp for UTC 00:00 Dec 31 1989).
  @fit_utc_reference_s 631_065_600

  # ``date_time`` typed fields for which value is below ``FIT_DATETIME_MIN``
  # represent the number of seconds elapsed since device power on.
  # @fit_datetime_min 0x10000000

  def process_record(%FitData{fields: fields, def_mesg: %{mesg_type: %{name: :hr}}} = fdm) do
    if Enum.find(fields, &(Field.name(&1) == :event_timestamp_12)) do
      fields =
        Enum.map(fields, fn
          %{field: %{name: :event_timestamp}, value: value} = field when is_float(value) ->
            # A corrupted field definition can make the value too large for a DateTime: it is left as it is.
            case DateTime.from_unix(trunc(@fit_utc_reference_s + value)) do
              {:ok, date_time} ->
                fraction =
                  value
                  |> Decimal.from_float()
                  |> Decimal.round(6)
                  |> Cldr.Digits.fraction_as_integer()

                %{field | units: nil, value: Map.put(date_time, :microsecond, {fraction, 6})}

              {:error, _reason} ->
                field
            end

          field ->
            field
        end)

      %{fdm | fields: fields}
    else
      fdm
    end
  end

  def process_record(record), do: record

  def process_field_data(%FieldData{value: nil} = fd), do: fd

  def process_field_data(%FieldData{value: value} = fd) do
    %{
      fd
      | value: process_field_value(value, fd.field),
        value_label:
          case fd do
            %{field: %{type: %{values: %{^value => %{name: name}}}}} ->
              name

            _ ->
              nil
          end
    }
  end

  defp process_field_value(value, %{type: %FieldType{name: :date_time}}), do: to_date_time(value, & &1)

  defp process_field_value(value, %{type: %FieldType{name: :local_date_time}}),
    do: to_date_time(value, &DateTime.to_naive/1)

  defp process_field_value(value, %{type: %FieldType{}}), do: value
  defp process_field_value(value, %{type: %BaseType{}}), do: value

  # A corrupted field definition can give a date_time field several elements, or a base type that is not an
  # integer: each element converts on its own, one that is not a valid timestamp is left as it is.
  defp to_date_time(values, finish) when is_list(values), do: Enum.map(values, &to_date_time(&1, finish))

  defp to_date_time(value, finish) when is_integer(value) do
    case DateTime.from_unix(@fit_utc_reference_s + value) do
      {:ok, date_time} -> finish.(date_time)
      {:error, _reason} -> value
    end
  end

  defp to_date_time(value, _finish), do: value
end
