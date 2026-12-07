defmodule ExtFit.Types.BaseType do
  @moduledoc """
  FIT base type (for example `:uint8`) with its numeric `:id`, byte `:size` and
  `:invalid` marker value.
  """
  @enforce_keys [:name, :id, :size, :invalid]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          name: atom(),
          id: non_neg_integer(),
          size: non_neg_integer(),
          invalid: non_neg_integer()
        }

  defimpl Inspect do
    import Inspect.Algebra

    def inspect(%{name: name, id: id}, opts) do
      id = to_doc(id, Map.put(opts, :base, :hex))

      doc = concat(["#BaseType<", id, ",", " ", ":" <> Atom.to_string(name), ">"])
      IO.iodata_to_binary(Inspect.Algebra.format(doc, :infinity))
    end
  end
end

defmodule ExtFit.Types.FieldType do
  @moduledoc """
  A named profile type stored as a `:base_type`. `:values` maps raw numbers to
  `ExtFit.Types.FieldTypeValue`.
  """
  @derive {Inspect, except: ~w(values)a}
  defstruct name: nil, base_type: nil, values: %{}

  @type t() :: %__MODULE__{
          name: atom(),
          base_type: ExtFit.Types.BaseType.t(),
          # values: %{non_neg_integer() => ExtFit.Types.FieldTypeValue.t()}
          values: %{non_neg_integer() => ExtFit.Types.FieldTypeValue.t()}
        }
end

defmodule ExtFit.Types.FieldTypeValue do
  @moduledoc """
  One enum entry of an `ExtFit.Types.FieldType`: raw `:num` and its `:name`.
  """
  defstruct num: nil, name: nil

  @type t() :: %__MODULE__{
          name: String.t() | boolean(),
          num: non_neg_integer()
        }
end

defmodule ExtFit.Types.Field do
  @moduledoc """
  A field of a profile message: `:name`, `:num`, `:type`, `:scale`, `:offset`,
  `:units`, its `:components` and `:subfields`. `:array` is `false`, `true` or a
  fixed element count.
  """
  @derive {Inspect, optional: ~w(scale offset units components array subfields)a}
  defstruct name: nil,
            type: nil,
            num: nil,
            scale: nil,
            offset: nil,
            units: nil,
            components: [],
            array: false,
            subfields: []

  @type t() :: %__MODULE__{
          name: atom(),
          num: non_neg_integer(),
          type: ExtFit.Types.FieldType.t() | ExtFit.Types.BaseType.t(),
          scale: nil | number(),
          offset: nil | integer(),
          units: nil | String.t(),
          components: list(ExtFit.Types.ComponentField.t()),
          array: boolean() | pos_integer(),
          subfields: list(ExtFit.Types.Subfield.t())
        }
end

defmodule ExtFit.Types.Subfield do
  @moduledoc """
  Alternative interpretation of an `ExtFit.Types.Field`, selected when one of its
  `:ref_fields` matches a value in the same message. Subfields keep the order of
  Garmin's profile, and when several match, the first one wins.
  """
  @derive {Inspect, optional: ~w(scale offset units components ref_fields)a}
  defstruct name: nil,
            type: nil,
            num: nil,
            scale: nil,
            offset: nil,
            units: nil,
            components: [],
            ref_fields: []

  @type t() :: %__MODULE__{
          name: atom(),
          num: non_neg_integer(),
          # type: ExtFit.Profile.Types.t() | ExtFit.Types.BaseType.t(),
          scale: nil | number(),
          offset: nil | integer(),
          units: nil | String.t(),
          components: list(ExtFit.Types.ComponentField.t()),
          ref_fields: list(ExtFit.Types.ReferenceField.t())
        }
end

defmodule ExtFit.Types.DevField do
  @moduledoc """
  A developer-defined field: `:name`, `:num`, `:units`, `:native_field_num`,
  `:dev_data_index` and its `:type` (an `ExtFit.Types.BaseType`). `:name` is the
  string from the file's `field_description` message. `:name`, `:num`, `:units` and
  `:native_field_num` are `nil` when the file omits them (or leaves a string empty); `:type`
  falls back to `:byte`.
  """
  defstruct dev_data_index: nil, name: nil, type: nil, num: nil, units: nil, native_field_num: nil

  @type t() :: %__MODULE__{
          name: nil | String.t(),
          num: nil | non_neg_integer(),
          native_field_num: nil | non_neg_integer(),
          dev_data_index: non_neg_integer(),
          units: nil | String.t(),
          type: ExtFit.Types.BaseType.t()
        }
end

defmodule ExtFit.Types.ReferenceField do
  @moduledoc """
  Condition of an `ExtFit.Types.Subfield`. Matching compares only `:num` and
  `:raw_value` with the message's fields.
  """
  defstruct name: nil, value: nil, raw_value: nil, num: nil

  @type t() :: %__MODULE__{
          name: atom(),
          num: non_neg_integer(),
          value: any(),
          raw_value: non_neg_integer()
        }
end

defmodule ExtFit.Types.ComponentField do
  @moduledoc """
  A component of a packed `ExtFit.Types.Field`: `:bits` wide at `:bit_offset`,
  decoded into the field `:name` / `:num`, optionally `:is_accumulated`.
  Its `:scale` and `:offset` override the target field's. The decoded field keeps the target's
  `:units`, as the FIT SDK does; `:units` here is not used.
  """
  @derive {Inspect, optional: ~w(scale offset units is_accumulated)a}
  defstruct name: nil,
            num: nil,
            scale: nil,
            offset: nil,
            units: nil,
            is_accumulated: false,
            bits: nil,
            bit_offset: nil

  @type t() :: %__MODULE__{
          name: atom(),
          num: non_neg_integer(),
          scale: nil | number(),
          offset: nil | integer(),
          units: nil | String.t(),
          is_accumulated: nil | boolean(),
          bits: non_neg_integer(),
          bit_offset: non_neg_integer()
        }
end

defmodule ExtFit.Types.MessageType do
  @moduledoc false
  defstruct name: nil, num: nil, fields: []

  @type t() :: %__MODULE__{
          name: atom(),
          num: non_neg_integer(),
          fields: list(ExtFit.Types.Field.t())
        }
end

defmodule ExtFit.Types.FieldDefinition do
  @moduledoc """
  Layout of one field in an `ExtFit.Record.FitDefinition`: field number `:num`,
  `:size` in bytes and the profile `:field` (`nil` if unknown). `:base_type` is
  the file's, or `:byte` when `:size` is not a multiple of its size.
  `:base_type_byte` is the base type byte as stored in the file (0..255), with the
  endian-ability bit and the original type even when `:base_type` fell back to `:byte`.
  """
  @derive {Inspect, except: ~w(base_type_byte)a}
  defstruct field: nil, num: nil, base_type: nil, base_type_byte: nil, size: nil

  @type t() :: %__MODULE__{
          num: non_neg_integer(),
          field: nil | ExtFit.Types.Field.t(),
          base_type: ExtFit.Types.BaseType.t(),
          base_type_byte: 0..255,
          size: non_neg_integer()
        }
end

defmodule ExtFit.Types.DevFieldDefinition do
  @moduledoc """
  Layout of one developer field in an `ExtFit.Record.FitDefinition`: `:num`,
  `:size`, `:dev_data_index`, `:base_type` and the matching `:field`. `:field` is `nil` when no
  `field_description` declared the field (its bytes are kept, `:base_type` is then `:byte`).
  `:base_type` is also `:byte` when `:size` is not a multiple of the declared type's size.
  """
  defstruct field: nil, dev_data_index: nil, num: nil, size: nil, base_type: nil

  @type t() :: %__MODULE__{
          num: non_neg_integer(),
          size: non_neg_integer(),
          field: nil | ExtFit.Types.DevField.t(),
          base_type: ExtFit.Types.BaseType.t(),
          dev_data_index: non_neg_integer()
        }
end

defmodule ExtFit.Types.FieldData do
  @moduledoc """
  A decoded field value. Fields:

    * `:value` - `:raw_value` divided by scale, minus offset (not for developer
      fields), then changed by the `:processors` (by default: `DateTime` for
      `date_time`, `NaiveDateTime` for `local_date_time`, degrees for semicircles,
      `DateTime` for `hr` event timestamps). `nil` for invalid or unknown fields (no scale, offset or
      processor is known).
    * `:raw_value` - the stored value; `nil` if invalid. A field with no profile definition has a
      `:raw_value`, read by its base type alone, and a `nil` `:value`; a developer field no
      field_description declared has neither (its bytes are not read). An array keeps one slot per
      element: a byte array keeps its `0xFF` bytes, any other array has `nil` for an invalid element,
      and an array whose elements are all invalid is `nil`. Accumulated components hold the
      accumulated value, an expanded component equal to its target field's invalid value
      (after the target's scale and offset) is `nil`, strings are decoded (an empty or all-null string
      is invalid). For the compressed-header timestamp it is the 5-bit time offset.
    * `:field` - `ExtFit.Types.Field`, `ExtFit.Types.Subfield` (once resolved),
      `ExtFit.Types.DevField`, or `nil` if unknown.
    * `:field_def` - the `ExtFit.Types.FieldDefinition` or `ExtFit.Types.DevFieldDefinition`
      read from the file; the source `ExtFit.Types.Field` for an expanded
      component, or the `ExtFit.Types.Subfield` for a component of a subfield;
      `nil` for the compressed-header timestamp.
    * `:parent_field` - the `ExtFit.Types.ComponentField` the value was extracted
      from (the top-level one when nested), or the `ExtFit.Types.Field` when a
      subfield matched; otherwise `nil`.
    * `:units` - copied from the field; processors may overwrite it.
    * `:value_label` - enum name (a string, or a boolean for `bool` fields), set by
      `ExtFit.Processor.DefaultProcessor` when the field's type names the value.
    * `:bytes` - the field's stored bytes, a sub-binary of the decoded input. Set only
      on a field that maps to one `:field_def` of the file's definition; `nil` for
      expanded components and the compressed-header timestamp.
  """
  alias ExtFit.Field
  alias ExtFit.Types.Subfield

  @derive {Inspect, except: ~w(bytes)a}
  defstruct field_def: nil,
            field: nil,
            parent_field: nil,
            value: nil,
            raw_value: nil,
            units: nil,
            value_label: nil,
            bytes: nil

  @type t() :: %__MODULE__{
          field_def:
            nil
            | ExtFit.Types.FieldDefinition.t()
            | ExtFit.Types.DevFieldDefinition.t()
            | ExtFit.Types.Field.t()
            | Subfield.t(),
          field: nil | ExtFit.Types.Field.t() | Subfield.t() | ExtFit.Types.DevField.t(),
          parent_field: nil | ExtFit.Types.Field.t() | ExtFit.Types.ComponentField.t(),
          value: any(),
          raw_value: nil | number() | String.t() | list(number() | nil),
          units: nil | String.t(),
          value_label: nil | String.t() | boolean(),
          bytes: nil | binary()
        }

  @doc """
  Used for inspecting and debugging records. Don't depend on output from it.
  """
  def debug(%__MODULE__{} = fd) do
    details =
      [fd.value_label, inspect(fd.value || fd.raw_value), fd.units]
      |> Enum.filter(&(&1 && &1 != ""))
      |> Enum.join(", ")

    "#{Field.name(fd)}(#{details})"
  end
end

defmodule ExtFit.Types do
  @moduledoc false
  alias ExtFit.Profile
  alias ExtFit.Types.BaseType

  @base_type_byte %BaseType{
    name: :byte,
    id: 0x0D,
    size: 1,
    invalid: :binary.decode_unsigned(<<0xFF>>, :little)
  }

  @base_types %{
    0x00 => %BaseType{name: :enum, id: 0x00, size: 1, invalid: :binary.decode_unsigned(<<0xFF>>, :big)},
    0x01 => %BaseType{name: :sint8, id: 0x01, size: 1, invalid: :binary.decode_unsigned(<<0x7F>>, :big)},
    0x02 => %BaseType{name: :uint8, id: 0x02, size: 1, invalid: :binary.decode_unsigned(<<0xFF>>, :big)},
    0x83 => %BaseType{
      name: :sint16,
      id: 0x83,
      size: 2,
      invalid: :binary.decode_unsigned(<<0x7F, 0xFF>>, :big)
    },
    0x84 => %BaseType{
      name: :uint16,
      id: 0x84,
      size: 2,
      invalid: :binary.decode_unsigned(<<0xFF, 0xFF>>, :big)
    },
    0x85 => %BaseType{
      name: :sint32,
      id: 0x85,
      size: 4,
      invalid: :binary.decode_unsigned(<<0x7F, 0xFF, 0xFF, 0xFF>>, :big)
    },
    0x86 => %BaseType{
      name: :uint32,
      id: 0x86,
      size: 4,
      invalid: :binary.decode_unsigned(<<0xFF, 0xFF, 0xFF, 0xFF>>, :big)
    },
    0x07 => %BaseType{
      name: :string,
      id: 0x07,
      size: 1,
      invalid: :binary.decode_unsigned(<<0>>, :big)
    },
    0x88 => %BaseType{
      name: :float32,
      id: 0x88,
      size: 4,
      invalid: :binary.decode_unsigned(<<0xFF, 0xFF, 0xFF, 0xFF>>, :big)
    },
    0x89 => %BaseType{
      name: :float64,
      id: 0x89,
      size: 8,
      invalid: :binary.decode_unsigned(<<0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF>>, :big)
    },
    0x0A => %BaseType{name: :uint8z, id: 0x0A, size: 1, invalid: :binary.decode_unsigned(<<0x00>>, :big)},
    0x8B => %BaseType{name: :uint16z, id: 0x8B, size: 2, invalid: :binary.decode_unsigned(<<0x00, 0x00>>, :big)},
    0x8C => %BaseType{
      name: :uint32z,
      id: 0x8C,
      size: 4,
      invalid: :binary.decode_unsigned(<<0x00, 0x00, 0x00, 0x00>>, :big)
    },
    0x8E => %BaseType{
      name: :sint64,
      id: 0x8E,
      size: 8,
      invalid: :binary.decode_unsigned(<<0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF>>, :big)
    },
    0x0D => @base_type_byte,
    0x8F => %BaseType{
      name: :uint64,
      id: 0x8F,
      size: 8,
      invalid: :binary.decode_unsigned(<<0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00>>, :big)
    },
    0x90 => %BaseType{
      name: :uint64z,
      id: 0x90,
      size: 8,
      invalid: :binary.decode_unsigned(<<0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00>>, :big)
    }
  }

  @base_type_by_name Map.new(@base_types, fn {_, type} -> {type.name, type} end)

  # Orders matters here!!!
  @base_type_num [
    0x00,
    0x01,
    0x02,
    0x83,
    0x84,
    0x85,
    0x86,
    0x07,
    0x88,
    0x89,
    0x0A,
    0x8B,
    0x8C,
    0x0D,
    0x8E,
    0x8F,
    0x90
  ]

  def base_type_byte, do: @base_type_byte
  def base_type_by_name(name) when is_atom(name), do: Map.get(@base_type_by_name, name)
  def base_type_by_num(num), do: Map.fetch!(@base_types, Enum.at(@base_type_num, num) || 0x0D)
  def base_type_by_id(id), do: Map.get(@base_types, id) || @base_type_byte
  def base_types, do: @base_types

  def by_name(name) when is_atom(name) do
    base_type_by_name(name) || Profile.Types.by_name(name)
  end

  def expected(value, expected) do
    if value == expected, do: nil, else: value
  end
end
