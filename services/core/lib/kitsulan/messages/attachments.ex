defmodule Kitsulan.Messages.Attachments do
  @moduledoc """
  Спойлер и описание вложения после отправки (Р290). Вложение — по номеру в сообщении и его BLAKE3:
  файл на этом месте должен совпасть. Меняются сведения о файле, а не текст — сообщение не
  помечается изменённым (`Kitsulan.Messages.Store.set_attachments!/2`). Кто может менять, решает
  команда канала: в гильдии — автор и право `manage_messages`, в личном — автор.
  """

  alias Kitsulan.{Error, Files, Repo}
  alias Kitsulan.Messages.{Message, Store}

  @typedoc "Что поменять; `nil` — оставить как есть. Пустое описание — убрать."
  @type changes :: %{spoiler: boolean() | nil, description: String.t() | nil}

  @spec edit(Message.t(), non_neg_integer(), binary(), changes()) ::
          :unchanged | {:changed, Message.t(), pos_integer()} | {:error, Error.t()}
  def edit(%Message{} = message, index, blake3, changes) do
    with :ok <- Store.not_forward(message),
         {:ok, file} <- at(message, index, blake3),
         {:ok, wanted} <- wanted(changes) do
      current = %{
        "spoiler" => file["spoiler"] == true,
        "description" => file["description"] || ""
      }

      next = Map.merge(current, wanted)

      if next == current do
        :unchanged
      else
        attachments = List.replace_at(message.attachments, index, Map.merge(file, next))

        {:ok, {updated, pts}} =
          Repo.transaction(fn -> Store.set_attachments!(message, attachments) end)

        {:changed, updated, pts}
      end
    end
  end

  defp at(message, index, blake3) do
    hex = Base.encode16(blake3, case: :lower)

    case Enum.at(message.attachments, index) do
      %{"blake3" => ^hex} = file -> {:ok, file}
      _ -> {:error, Error.new(:not_found, "вложения нет")}
    end
  end

  # Предел описания — как при отправке (`Kitsulan.Files.attach/4`).
  defp wanted(%{spoiler: spoiler, description: description}) do
    max = Files.max_description()

    if is_binary(description) and String.length(description) > max do
      {:error, Error.invalid("description", "не длиннее #{max} символов")}
    else
      {:ok,
       %{"spoiler" => spoiler, "description" => description && String.trim(description)}
       |> Map.reject(fn {_key, value} -> is_nil(value) end)}
    end
  end
end
