defmodule Kitsulan.Mutations do
  @moduledoc """
  Мутации клиентов (Ш5.3г, Р89): ответ на каждую — на срок журнала, чтобы
  повтор после обрыва ответил тем же, не выполняясь снова. Ключ — человек,
  клиент (устройство сессии или связь инстансов, Р100) и id мутации.
  """

  import Ecto.Query

  alias Kitsulan.Repo

  defmodule Row do
    @moduledoc false
    use Ecto.Schema

    @primary_key false
    schema "mutations" do
      field :user_id, :id, primary_key: true
      field :client_id, :id, primary_key: true
      field :mutation_id, Kitsulan.UInt64, primary_key: true
      field :kind, :string
      field :result, :binary
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  @doc "Ответ, сохранённый для этой мутации (`MutationResult` в бинарном виде); nil — не выполняли."
  @spec replay(non_neg_integer(), non_neg_integer(), non_neg_integer()) :: binary() | nil
  def replay(user_id, client_id, mutation_id) do
    Repo.one(
      from r in Row,
        where: r.user_id == ^user_id and r.client_id == ^client_id,
        where: r.mutation_id == type(^mutation_id, Kitsulan.UInt64),
        select: r.result
    )
  end

  @doc """
  Запомнить ответ. Две копии одной мутации разом (два соединения устройства) —
  первая запись остаётся.
  """
  @spec record!(non_neg_integer(), non_neg_integer(), non_neg_integer(), atom(), binary()) :: :ok
  def record!(user_id, client_id, mutation_id, kind, result) do
    Repo.insert_all(
      Row,
      [
        %{
          user_id: user_id,
          client_id: client_id,
          mutation_id: mutation_id,
          kind: Atom.to_string(kind),
          result: result,
          inserted_at: DateTime.utc_now()
        }
      ],
      on_conflict: :nothing
    )

    :ok
  end

  @doc "Убрать ответы старше `before` — уборка (`Kitsulan.Janitor`)."
  @spec drop_before(DateTime.t()) :: non_neg_integer()
  def drop_before(before) do
    {count, _} = Repo.delete_all(from r in Row, where: r.inserted_at < ^before)
    count
  end
end
