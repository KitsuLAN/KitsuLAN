defmodule Kitsulan.Files.ImageFields do
  @moduledoc """
  Поля-картинки записи в `kitsulan:instance` Kitsunebi: картинки сообщества (Р282, Р289) и визитка
  инстанса (Р291). Видит любой человек инстанса, до входа — по адресу на один файл
  (`Kitsulan.Files.public_image/1`). Путь у всех один:

  1. Ссылка на присланную картинку — до записи (`ref/2`): запрос в Kitsunebi не держит транзакцию
     и процесс записи. Ядро проверяет, что это картинка не больше предела, и берёт её размеры, если
     они нужны полю.
  2. Запись пишет поля (`changes/2`) и в той же транзакции отпускает заменённые и убранные картинки,
     а также лишнюю ссылку на ту, что уже стояла (`released/3`).
  3. Запись не прошла — вызывающий снимает поставленные ссылки (`release/1`).

  Набор полей — `t()`: поле картинки (`*_blake3`) → поля её ширины и высоты или `nil`, если размеры
  не нужны. В атрибутах пустая строка — убрать картинку.
  """

  alias Kitsulan.{Error, Files, Instance, Repo}

  @type t :: [{atom(), {atom(), atom()} | nil}]

  @doc "Поля картинок и их размеров — их пишет `changes/2`, а не прочие правила записи."
  @spec keys(t()) :: [atom()]
  def keys(fields) do
    Enum.flat_map(fields, fn
      {field, nil} -> [field]
      {field, {width, height}} -> [field, width, height]
    end)
  end

  @doc """
  Ссылки на присланные картинки: `{:ok, поставленные, атрибуты с размерами}`. Не картинка, больше
  предела, нет файла — ошибка у своего поля, уже поставленные ссылки сняты. `opts`: `max_bytes` —
  предел (по умолчанию — картинки профиля инстанса), `static: true` — без анимации (значок роли).
  """
  @spec ref(t(), map(), keyword()) :: {:ok, [binary()], map()} | {:error, Error.t()}
  def ref(fields, attrs, opts \\ []) do
    max = Keyword.get_lazy(opts, :max_bytes, fn -> Instance.limits().max_profile_image_bytes end)
    static? = Keyword.get(opts, :static, false)

    Enum.reduce_while(fields, {:ok, [], attrs}, fn {field, sizes}, {:ok, refs, attrs} ->
      case Map.get(attrs, field) do
        value when value in [nil, ""] ->
          {:cont, {:ok, refs, attrs}}

        <<_::binary-size(32)>> = hash ->
          case Files.profile_image(hash, max, Atom.to_string(field)) do
            {:ok, %{animated: true}} when static? ->
              error = Error.invalid(Atom.to_string(field), "картинка без анимации")
              {:halt, {:error, error, [hash | refs]}}

            {:ok, size} ->
              {:cont, {:ok, [hash | refs], put_size(attrs, sizes, size)}}

            {:error, error} ->
              {:halt, {:error, error, refs}}
          end

        _other ->
          {:halt, {:error, Error.invalid(Atom.to_string(field), "32 байта BLAKE3"), refs}}
      end
    end)
    |> case do
      {:ok, refs, attrs} ->
        {:ok, refs, attrs}

      {:error, error, refs} ->
        release(refs)
        {:error, error}
    end
  end

  @doc "Снять ссылки, поставленные `ref/2`, — запись не прошла."
  @spec release([binary()]) :: :ok
  def release([]), do: :ok

  def release(hashes) do
    {:ok, :ok} = Repo.transaction(fn -> Files.release_profile_images!(hashes) end)
    :ok
  end

  @doc "Изменения записи: картинка с размерами; пусто — убрать вместе с размерами."
  @spec changes(t(), map()) :: keyword()
  def changes(fields, attrs) do
    Enum.flat_map(fields, fn {field, sizes} ->
      case Map.get(attrs, field) do
        nil -> []
        "" -> [{field, nil} | sizes(sizes, nil, nil)]
        hash -> [{field, hash} | sizes(sizes, size_of(attrs, sizes))]
      end
    end)
  end

  @doc """
  Что отпустить после записи `attrs` поверх `record`: заменённые и убранные картинки и лишнюю
  ссылку на ту, что уже стояла (её `ref/2` поставил ещё раз).
  """
  @spec released(t(), map(), map()) :: [binary()]
  def released(fields, record, attrs) do
    for {field, _sizes} <- fields,
        new = Map.get(attrs, field),
        is_binary(new),
        old = Map.get(record, field),
        hash = if(new == old, do: new, else: old),
        hash != nil,
        do: hash
  end

  defp put_size(attrs, nil, _size), do: attrs

  defp put_size(attrs, {width, height}, size),
    do: attrs |> Map.put(width, size.width) |> Map.put(height, size.height)

  defp size_of(_attrs, nil), do: {nil, nil}
  defp size_of(attrs, {width, height}), do: {Map.get(attrs, width), Map.get(attrs, height)}

  defp sizes(sizes, {width_value, height_value}), do: sizes(sizes, width_value, height_value)

  defp sizes(nil, _width_value, _height_value), do: []

  defp sizes({width, height}, width_value, height_value),
    do: [{width, width_value}, {height, height_value}]
end
