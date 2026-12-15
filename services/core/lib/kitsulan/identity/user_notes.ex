defmodule Kitsulan.Identity.UserNotes do
  @moduledoc "Частные заметки автора о людях. В профили и события сообществ не попадают (Р393)."
  import Ecto.Query
  alias Kitsulan.{Error, Profiles, Repo}
  alias Kitsulan.Identity.User

  def list(user_id) do
    Repo.all(
      from n in "user_notes",
        where: n.user_id == ^user_id,
        select: %{target_id: n.target_id, note: n.note}
    )
  end

  defp row(user_id, target_id) do
    from n in "user_notes", where: n.user_id == ^user_id and n.target_id == ^target_id
  end

  def get(user_id, target_id) do
    Repo.one(from n in row(user_id, target_id), select: n.note) || ""
  end

  def set(user_id, target_id, text) do
    note = String.trim(text)

    cond do
      target_id not in 1..9_223_372_036_854_775_807 ->
        {:error, Error.invalid("target_id", "неверный идентификатор")}

      note == "" ->
        # Удалить своё можно и после выхода из последнего общего сообщества.
        {count, _} = Repo.delete_all(row(user_id, target_id))
        if count > 0, do: notify(user_id, target_id)
        :ok

      String.contains?(note, <<0>>) or byte_size(note) > 1024 or
          length(String.codepoints(note)) > 256 ->
        {:error, Error.invalid("note", "заметка должна содержать не больше 256 символов")}

      not Repo.exists?(from u in User, where: u.id == ^target_id) or
          not Profiles.visible?(user_id, target_id) ->
        {:error, Error.new(:not_found, "пользователь не найден")}

      true ->
        Repo.insert_all("user_notes", [%{user_id: user_id, target_id: target_id, note: note}],
          on_conflict: {:replace, [:note]},
          conflict_target: [:user_id, :target_id]
        )

        notify(user_id, target_id)
        :ok
    end
  end

  defp notify(user_id, target_id) do
    Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user_id}", {:user_note_updated, target_id})
  end
end
