defmodule KitsulanWeb.NumberRange do
  @moduledoc """
  Беззнаковые 64-битные числа запроса (`fixed64`, `uint64`) — в пределах
  знакового `bigint`, в котором ядро их хранит и ищет: идентификаторы
  (Snowflake), `pts`, время. Больше 2^63−1 таких чисел не бывает, и до базы
  они не доходят: иначе запрос падает на кодировании параметров Postgrex, и
  вместо «нет такого» клиент получает 500.

  Полный диапазон — только у полей-наборов битов: `nonce` и `mutation_id`
  (в базе — `Kitsulan.UInt64`) и маски прав `allow`, `deny`, `permissions`
  (ядро режет их до известных битов). Правило — docs/contracts/transport.md § 1,
  «Пределы 64-битных чисел».

  Проверка обходит запрос по описанию полей protobuf: вложенные сообщения,
  повторяющиеся поля, `oneof` и `map`.
  """
  import Bitwise

  @max (1 <<< 63) - 1
  @full_range ~w(nonce mutation_id allow deny permissions)a
  @unsigned [:fixed64, :uint64]

  @doc "`:ok` или путь первого поля вне предела, например `overwrites.target_id`."
  @spec check(struct()) :: :ok | {:error, String.t()}
  def check(%module{} = message), do: walk(module, message, "") || :ok

  defp walk(module, message, prefix) do
    props = module.__message_props__()
    oneofs = Map.new(props.oneof, fn {name, index} -> {index, name} end)

    Enum.find_value(props.field_props, fn {_tag, field} ->
      case value(message, field, oneofs) do
        nil -> nil
        value -> field_error(field, value, prefix <> field.name)
      end
    end)
  end

  defp value(message, %{oneof: nil, name_atom: name}, _oneofs), do: Map.get(message, name)

  defp value(message, %{oneof: index, name_atom: name}, oneofs) do
    case Map.get(message, oneofs[index]) do
      {^name, value} -> value
      _other -> nil
    end
  end

  defp field_error(%{name_atom: name}, _value, _path) when name in @full_range, do: nil

  defp field_error(field, value, path),
    do: field |> items(value) |> Enum.find_value(&item_error(field, &1, path))

  defp items(%{map?: true, type: entry}, map),
    do: Enum.map(map, fn {key, value} -> struct(entry, key: key, value: value) end)

  defp items(%{repeated?: true}, list), do: list
  defp items(_field, value), do: [value]

  defp item_error(%{type: type}, number, path)
       when type in @unsigned and is_integer(number) and number > @max,
       do: {:error, path}

  defp item_error(%{embedded?: true, type: module}, %_{} = message, path),
    do: walk(module, message, path <> ".")

  defp item_error(_field, _item, _path), do: nil
end
