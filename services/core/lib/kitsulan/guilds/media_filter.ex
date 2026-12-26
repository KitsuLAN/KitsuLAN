defmodule Kitsulan.Guilds.MediaFilter do
  @moduledoc """
  Правила 2.3.2 для новых медиа сообщества. Ветка использует родительский канал.
  Наличие роли проверяем по Member.role_ids без @everyone. Для интеграции без
  участника нельзя предполагать наличие роли. Настройка каталога не меняет
  выбранный владельцем режим после снятия с публикации.
  """
  alias Kitsulan.Guilds.Mature

  @type mode :: :disabled | :without_roles | :everyone
  @type outcome :: :clear | :sensitive | :unverified

  @type host_mode :: :off | :normal | :strict
  @spec host_mode() :: host_mode()
  def host_mode, do: Application.get_env(:kitsulan, :media_filter_mode, :off)

  @spec mode(map(), map(), boolean(), host_mode()) :: mode()
  def mode(guild, channel, published?, host) do
    cond do
      host == :off -> :disabled
      Mature.adult?(guild, channel) -> :disabled
      host == :strict or published? -> :everyone
      guild.explicit_content_filter == 0 -> :disabled
      guild.explicit_content_filter == 1 -> :without_roles
      true -> :everyone
    end
  end

  @spec required?(mode(), map() | nil) :: boolean()
  def required?(:disabled, _), do: false
  def required?(:without_roles, %{role_ids: [_ | _]}), do: false
  def required?(_, _), do: true

  @doc """
  Только результат запрошенной проверки. Неполный ответ, отказ и таймаут
  требуют предупреждения. Этот результат не снимает отметки автора и источника.
  """
  @spec outcome(term()) :: outcome()
  def outcome({:ok, :clear}), do: :clear
  def outcome({:ok, :sensitive}), do: :sensitive
  def outcome(_), do: :unverified

  alias Kitsulan.Guilds.Server
  alias Kitsulan.Files
  alias Kitsulan.Messages.Embeds

  # Никаких внешних вызовов в процессе сообщества. При смене режима между
  # проверкой и публикацией отсутствие результата означает предупреждение.
  def prepare(0, _, _, _, _), do: %{}
  def prepare(_, _, _, [], []), do: %{}

  def prepare(guild, channel, actor, files, embeds) do
    if host_mode() == :off do
      %{}
    else
      scan(guild, channel, actor, files, embeds)
    end
  end

  defp scan(guild, channel, actor, files, embeds) do
    media = Enum.filter(files ++ Embeds.files(embeds), &media?/1)

    if media != [] and Server.run(guild, {__MODULE__, :policy, [channel, actor]}) == {:ok, true} do
      deadline = System.monotonic_time(:millisecond) + 6500

      media
      |> Enum.uniq_by(& &1["blake3"])
      |> Map.new(fn file ->
        result =
          if System.monotonic_time(:millisecond) < deadline,
            do: outcome(Files.MediaScan.check(file, deadline)),
            else: :unverified

        {file["blake3"], result}
      end)
    else
      %{}
    end
  end

  def policy(state, channel, actor), do: {:ok, enabled?(state, channel, actor), state, []}

  defp enabled?(state, id, actor) do
    channel =
      case state.threads[id] do
        nil -> state.channels[id]
        thread -> state.channels[thread.parent_id]
      end

    if channel do
      guild = state.guild

      required?(
        mode(guild, channel, guild.media_filter_required, host_mode()),
        state.members[actor]
      )
    else
      host_mode() != :off
    end
  end

  defp media?(%{"mime" => "image/" <> _}), do: true
  defp media?(%{"mime" => "video/" <> _}), do: true
  defp media?(_), do: false

  def apply_checks(state, channel, actor, files, embeds, checks) do
    if Enum.any?(files ++ Embeds.files(embeds), &media?/1) and enabled?(state, channel, actor) do
      apply_file = fn file ->
        if media?(file) do
          case Map.get(checks, file["blake3"], :unverified) do
            :clear ->
              file

            status ->
              Map.merge(file, %{"sensitive" => true, "media_check" => Atom.to_string(status)})
          end
        else
          file
        end
      end

      cards =
        Enum.map(embeds, fn card ->
          Enum.reduce(Embeds.image_keys(), card, fn key, acc ->
            if is_map(acc[key]), do: Map.update!(acc, key, apply_file), else: acc
          end)
        end)

      {Enum.map(files, apply_file), cards}
    else
      {files, embeds}
    end
  end
end
