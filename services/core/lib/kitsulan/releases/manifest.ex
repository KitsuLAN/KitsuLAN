defmodule Kitsulan.Releases.Manifest do
  @moduledoc """
  Манифест версии релиза (Р307, `docs/contracts/kitsunebi_release.md`): JSON формата
  `kitsunebi-release/1` — название, версия, заметки, файлы (путь, BLAKE3, размер). Ядро проверяет
  запрос по тем же правилам, по которым манифест разбирают клиенты и лаунчеры
  (`kitsunebi-core::release`): пути не выводят за пределы релиза ни на одной системе.

  Пределы ядра строже формата: до #{1000} файлов за версию — каждый файл ядро отмечает на узле
  отдельно.
  """

  alias Kitsulan.Error

  @format "kitsunebi-release/1"
  @max_files 1000
  @max_path 1024
  @max_name 64
  @max_version 64
  @max_notes 16 * 1024

  @typedoc "Файл версии: путь в релизе и BLAKE3 (32 байта); размер называет узел."
  @type file :: %{path: String.t(), blake3: binary()}

  @doc "Проверить запрос публикации: название и версия — без пробелов по краям."
  @spec check(%{name: String.t(), version: String.t(), notes: String.t(), files: [file()]}) ::
          {:ok, map()} | {:error, Error.t()}
  def check(attrs) do
    name = String.trim(attrs.name)
    version = String.trim(attrs.version)

    with :ok <- check_text("name", name, @max_name),
         :ok <-
           if(String.contains?(name, "/"),
             do: {:error, Error.invalid("name", "название без «/»")},
             else: :ok
           ),
         :ok <- check_text("version", version, @max_version),
         :ok <-
           if(byte_size(attrs.notes) <= @max_notes,
             do: :ok,
             else: {:error, Error.invalid("notes", "заметки — до 16 КиБ")}
           ),
         :ok <- check_files(attrs.files) do
      {:ok, %{attrs | name: name, version: version}}
    end
  end

  @doc "Манифест версии: файлы — `{путь, blake3, размер}` в порядке запроса."
  @spec encode(map(), [{String.t(), binary(), non_neg_integer()}]) :: binary()
  def encode(release, files) do
    Jason.encode!(%{
      "format" => @format,
      "name" => release.name,
      "version" => release.version,
      "notes" => release.notes,
      "files" =>
        for {path, hash, size} <- files do
          %{"path" => path, "blake3" => Base.encode16(hash, case: :lower), "size" => size}
        end,
      "includes" => []
    })
  end

  defp check_text(field, text, max) do
    cond do
      String.length(text) not in 1..max ->
        {:error,
         Error.invalid(field, "от 1 до #{max} символов",
           reason: if(text == "", do: :required, else: :too_long),
           params: %{max: max, unit: :chars}
         )}

      String.match?(text, ~r/[[:cntrl:]]/u) ->
        {:error, Error.invalid(field, "без управляющих символов", reason: :bad_format)}

      true ->
        :ok
    end
  end

  defp check_files(files) do
    paths = Enum.map(files, & &1.path)

    cond do
      length(files) not in 1..@max_files ->
        {:error, Error.invalid("files", "от 1 до #{@max_files} файлов")}

      Enum.any?(files, &(byte_size(&1.blake3) != 32)) ->
        {:error, Error.invalid("files.blake3", "32 байта BLAKE3")}

      bad = Enum.find(paths, &(not path?(&1))) ->
        {:error, Error.invalid("files.path", "путь «#{bad}» выходит за релиз или не переносим")}

      length(Enum.uniq(paths)) != length(paths) ->
        {:error, Error.invalid("files.path", "пути повторяются")}

      true ->
        :ok
    end
  end

  # Части через `/`, без пустых, `.` и `..`, без `\`, `:` и управляющих символов.
  defp path?(path) do
    byte_size(path) in 1..@max_path and String.valid?(path) and
      path
      |> String.split("/")
      |> Enum.all?(fn part ->
        part not in ["", ".", ".."] and not String.match?(part, ~r/[\\:[:cntrl:]]/u)
      end)
  end
end
