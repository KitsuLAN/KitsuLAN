defmodule Kitsulan.OptionalList do
  @moduledoc """
  Список, который в базе пустым не хранится: `[]` пишется как NULL, NULL
  читается как `[]`. Пустой массив Postgres занимает 16 байт в каждой строке,
  NULL — один бит (`docs/REVIEW_db.md` § 2.6); код видит всегда список.

      field :call_participant_ids, Kitsulan.OptionalList, of: :integer
  """
  use Ecto.ParameterizedType

  @impl true
  def init(opts), do: %{of: Keyword.fetch!(opts, :of)}

  @impl true
  def type(%{of: of}), do: {:array, of}

  @impl true
  def cast(nil, _params), do: {:ok, []}
  def cast(list, %{of: of}) when is_list(list), do: Ecto.Type.cast({:array, of}, list)
  def cast(_value, _params), do: :error

  @impl true
  def load(nil, _loader, _params), do: {:ok, []}
  def load(list, loader, %{of: of}), do: Ecto.Type.load({:array, of}, list, loader)

  @impl true
  def dump(empty, _dumper, _params) when empty in [nil, []], do: {:ok, nil}
  def dump(list, dumper, %{of: of}), do: Ecto.Type.dump({:array, of}, list, dumper)

  @impl true
  def equal?(a, b, _params), do: (a || []) == (b || [])
end
