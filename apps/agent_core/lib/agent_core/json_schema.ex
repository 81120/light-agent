defmodule AgentCore.JsonSchema do
  @moduledoc false

  alias AgentCore.Tool

  defp type_matches("object", value), do: is_map(value)
  defp type_matches("array", value), do: is_list(value)
  defp type_matches("string", value), do: is_binary(value)
  defp type_matches("number", value), do: is_number(value)

  defp type_matches("integer", value) when is_integer(value), do: true

  defp type_matches("integer", value) when is_float(value),
    do: value == trunc(value)

  defp type_matches("integer", _value), do: false

  defp type_matches("boolean", value), do: is_boolean(value)
  defp type_matches("null", value), do: is_nil(value)
  defp type_matches(_expected, _value), do: true

  defp validate_type(path, expected, value) do
    raw_types =
      cond do
        is_binary(expected) -> [expected]
        is_list(expected) -> Enum.filter(expected, &is_binary/1)
        true -> []
      end

    expected_types = Enum.reject(raw_types, &(&1 == "null"))
    value_is_null = is_nil(value)
    null_is_allowed = "null" in raw_types

    cond do
      value_is_null and null_is_allowed ->
        []

      expected_types == [] ->
        []

      Enum.any?(expected_types, &type_matches(&1, value)) ->
        []

      true ->
        ["#{path}: expected #{Enum.join(expected_types, " or ")}"]
    end
  end

  defp validate(schema, value, path) when is_map(schema) do
    errors =
      []
      |> prepend_if(Map.get(schema, "type"), fn t ->
        validate_type(path, t, value)
      end)
      |> prepend_enum(Map.get(schema, "enum"), value, path)
      |> prepend_const(Map.get(schema, "const"), value, path)
      |> prepend_minimum(Map.get(schema, "minimum"), value, path)
      |> prepend_maximum(Map.get(schema, "maximum"), value, path)
      |> prepend_min_length(Map.get(schema, "minLength"), value, path)
      |> prepend_max_length(Map.get(schema, "maxLength"), value, path)
      |> prepend_properties(Map.get(schema, "properties"), value, path, schema)
      |> prepend_if(Map.get(schema, "items"), fn item_schema ->
        validate_items(item_schema, value, path)
      end)
      |> prepend_if(Map.get(schema, "allOf"), fn schemas ->
        validate_all_of(schemas, value, path)
      end)
      |> prepend_any_of(Map.get(schema, "anyOf"), value, path)

    Enum.reverse(errors)
  end

  defp validate(_schema, _value, _path), do: []

  def validate_arguments(%Tool{} = tool, args) when is_map(args) do
    case validate(tool.parameters, args, "$") do
      [] -> :ok
      errors -> {:error, Enum.join(errors, "; ")}
    end
  end

  def validate_arguments(_tool, _args),
    do: {:error, "tool arguments must be a JSON object"}

  defp prepend_if(errors, nil, _fun), do: errors
  defp prepend_if(errors, expected, fun), do: fun.(expected) ++ errors

  defp prepend_enum(errors, nil, _value, _path), do: errors

  defp prepend_enum(errors, allowed, value, path) do
    if is_list(allowed) and not Enum.any?(allowed, &(&1 == value)) do
      ["#{path}: value is not one of the allowed values" | errors]
    else
      errors
    end
  end

  defp prepend_const(errors, nil, _value, _path), do: errors

  defp prepend_const(errors, expected, value, path) do
    if expected == value do
      errors
    else
      ["#{path}: value does not match const" | errors]
    end
  end

  defp prepend_minimum(errors, nil, _value, _path), do: errors

  defp prepend_minimum(errors, min, value, path) do
    cond do
      is_integer(min) and is_integer(value) and value < min ->
        ["#{path}: must be >= #{min}" | errors]

      is_float(min) and is_integer(value) and value < min ->
        ["#{path}: must be >= #{format_g(min)}" | errors]

      is_float(min) and is_float(value) and value < min ->
        ["#{path}: must be >= #{format_g(min)}" | errors]

      true ->
        errors
    end
  end

  defp prepend_maximum(errors, nil, _value, _path), do: errors

  defp prepend_maximum(errors, max, value, path) do
    cond do
      is_integer(max) and is_integer(value) and value > max ->
        ["#{path}: must be <= #{max}" | errors]

      is_float(max) and is_integer(value) and value > max ->
        ["#{path}: must be <= #{format_g(max)}" | errors]

      is_float(max) and is_float(value) and value > max ->
        ["#{path}: must be <= #{format_g(max)}" | errors]

      true ->
        errors
    end
  end

  defp prepend_min_length(errors, nil, _value, _path), do: errors

  defp prepend_min_length(errors, min, value, path) do
    if is_integer(min) and is_binary(value) and String.length(value) < min do
      ["#{path}: must have at least #{min} characters" | errors]
    else
      errors
    end
  end

  defp prepend_max_length(errors, nil, _value, _path), do: errors

  defp prepend_max_length(errors, max, value, path) do
    if is_integer(max) and is_binary(value) and String.length(value) > max do
      ["#{path}: must have at most #{max} characters" | errors]
    else
      errors
    end
  end

  defp prepend_properties(errors, nil, _value, _path, _schema), do: errors

  defp prepend_properties(errors, schemas, value, path, schema) do
    if is_map(schemas) and is_map(value) do
      errors =
        Enum.reduce(value, errors, fn {key, v}, errors ->
          case Map.get(schemas, key) do
            nil -> errors
            s -> validate(s, v, "#{path}.#{key}") ++ errors
          end
        end)

      errors =
        case Map.get(schema, "required") do
          reqs when is_list(reqs) ->
            Enum.reduce(reqs, errors, fn key, errors ->
              if is_binary(key) and not Map.has_key?(value, key) do
                ["#{path}: missing required property #{inspect(key)}" | errors]
              else
                errors
              end
            end)

          _ ->
            errors
        end

      case Map.get(schema, "additionalProperties") do
        false ->
          Enum.reduce(value, errors, fn {key, _}, errors ->
            if Map.has_key?(schemas, key) do
              errors
            else
              ["#{path}: unexpected property #{inspect(key)}" | errors]
            end
          end)

        _ ->
          errors
      end
    else
      errors
    end
  end

  defp validate_items(item_schema, value, path) do
    if is_list(value) do
      value
      |> Enum.with_index()
      |> Enum.flat_map(fn {v, i} ->
        validate(item_schema, v, "#{path}[#{i}]")
      end)
    else
      []
    end
  end

  defp validate_all_of(schemas, value, path) do
    if is_list(schemas) do
      Enum.flat_map(schemas, &validate(&1, value, path))
    else
      []
    end
  end

  defp prepend_any_of(errors, nil, _value, _path), do: errors

  defp prepend_any_of(errors, schemas, value, path) do
    if is_list(schemas) and
         not Enum.any?(schemas, fn s -> validate(s, value, path) == [] end) do
      ["#{path}: does not match anyOf" | errors]
    else
      errors
    end
  end

  defp format_g(f) do
    if f == trunc(f) and abs(f) < 1.0e15 do
      Integer.to_string(trunc(f))
    else
      Float.to_string(f)
    end
  end
end
