defmodule Kitsulan.Messages.Attachments do
  @moduledoc """
  Вложения после отправки. Вложение — по номеру в сообщении и его BLAKE3: файл на этом месте должен
  совпасть. Кто может менять, решает команда канала.

  - Спойлер и описание (Р290, `edit/4`): меняются сведения о файле, а не текст — сообщение не помечается
    изменённым (`Kitsulan.Messages.Store.set_attachments!/2`). В гильдии — автор и право
    `manage_messages`, в личном — автор.
  - Убрать вложение (Р352, `remove/3`) — только автор: сообщение помечается изменённым, ссылку на файл
    ядро снимает; последнее вложение сообщения без текста и стикеров — удаляется всё сообщение, как у
    Fluxer.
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

  @spec remove(Message.t(), non_neg_integer(), binary()) ::
          {:removed, Message.t(), pos_integer()}
          | {:deleted, non_neg_integer(), pos_integer()}
          | {:error, Error.t()}
  def remove(%Message{} = message, index, blake3) do
    with :ok <- Store.not_forward(message),
         {:ok, _file} <- at(message, index, blake3) do
      if message.content == "" and message.stickers == [] and length(message.attachments) == 1 do
        {:deleted, message.id, Store.delete!(message.channel_id, [message.id])}
      else
        {updated, pts} = Store.remove_attachment!(message, index)
        {:removed, updated, pts}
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
