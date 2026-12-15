defmodule Kitsulan.Files.Placement do
  @moduledoc """
  Политика размещения больших файлов (Ш6е, Р241, Р245–Р249): правила, где и сколько держать файл.

  - **Правило** — условия и действия. Условия (Р247): отправитель — администратор сервера (только
    встроенное правило), сообщество, роль в нём или канал, «больше N байтов». Действия (Р248):
    держать на сервере N дней, навсегда (закреп) или пока рой не здоров (срок 0); от скольких людей
    рой здоров; в квоту или вне её.
  - **Встроенные правила** — «по умолчанию» (7 дней, рой от двух, в квоту) и «администратор
    сервера» (навсегда, вне квоты): их нельзя удалить и нельзя менять их условия, действия — можно.
  - **Выбор** (Р246): срабатывает одно правило, целиком: администратор сервера → канал → роль в
    сообществе (самая высокая из ролей отправителя) → сообщество → правила без места → по
    умолчанию. На одном уровне правило с условием размера важнее, из нескольких — с большим порогом.
  - **Хранение** — одна строка со списком и версией (`placement_policy`); правят администратор
    целиком, с ожидаемой версией (как главную, Р113). Итог правила ложится на вложение снимком —
    правка не трогает уже отправленное.

  Правило в базе — карта со строковыми ключами: `id`, `title`, `builtin` (`nil`, `"default"`,
  `"instance_admin"`), `guild_id`, `role_id`, `channel_id`, `size_above`, `keep` (`"days"`,
  `"forever"`, `"until_swarm_healthy"`), `keep_days`, `healthy_people`, `outside_quota`.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Identity, Repo, Snowflake}
  alias Kitsulan.Guilds.Server

  @builtins [
    %{
      "id" => 1,
      "builtin" => "default",
      "title" => "По умолчанию",
      "keep" => "days",
      "keep_days" => 7,
      "healthy_people" => 2,
      "outside_quota" => false
    },
    %{
      "id" => 2,
      "builtin" => "instance_admin",
      "title" => "Администратор сервера",
      "keep" => "forever",
      "keep_days" => 0,
      "healthy_people" => 2,
      "outside_quota" => true
    }
  ]
  @keeps ~w(days forever until_swarm_healthy)
  @max_rules 100
  @max_title 100

  @typedoc "Итог правила для файла: держать (закреп или срок), порог здоровья роя, вне квоты ли."
  @type decision :: %{
          keep: :pin | {:until, integer()},
          healthy: pos_integer(),
          outside_quota: boolean(),
          rule_id: pos_integer()
        }

  @policy_key {:placement, :policy}

  @doc "Правила и их версия; встроенные — первыми. Из кеша (Р311), сброс — при сохранении."
  @spec get() :: %{version: non_neg_integer(), rules: [map()]}
  def get do
    {:ok, policy} =
      Kitsulan.Cache.fetch(@policy_key, fn ->
        case Repo.one(
               from p in "placement_policy", where: p.id == 1, select: {p.version, p.rules}
             ) do
          {version, rules} -> {:ok, %{version: version, rules: with_builtins(rules)}}
          nil -> {:ok, %{version: 0, rules: @builtins}}
        end
      end)

    policy
  end

  # Встроенные правила есть всегда — первыми, с теми действиями, что задал администратор.
  defp with_builtins(rules) do
    stored = Map.new(for %{"builtin" => b} = rule when is_binary(b) <- rules, do: {b, rule})
    builtins = for rule <- @builtins, do: Map.get(stored, rule["builtin"], rule)
    builtins ++ Enum.reject(rules, &is_binary(&1["builtin"]))
  end

  @doc """
  Заменить правила целиком. `expected_version` — версия, которую правил администратор: другая —
  `CONFLICT`. Неверное правило — `INVALID_ARGUMENT` с полем `rules[N].…`. Сохранение — в журнал
  инстанса (Р149, П6): версия «было → стало» и число правил.
  """
  @spec save(Kitsulan.Audit.actor(), [map()], non_neg_integer()) ::
          {:ok, %{version: pos_integer(), rules: [map()]}} | {:error, Error.t()}
  def save(actor, rules, expected_version) do
    with {:ok, rules} <- validate(rules) do
      Repo.transaction(fn ->
        current =
          Repo.one(
            from p in "placement_policy", where: p.id == 1, lock: "FOR UPDATE", select: p.version
          ) || 0

        if current != expected_version do
          Repo.rollback(
            Error.new(:conflict, "правила уже изменили — загрузите их заново",
              reason: :version_changed,
              params: %{version: current}
            )
          )
        else
          version = current + 1

          Repo.insert_all("placement_policy", [%{id: 1, version: version, rules: rules}],
            on_conflict: [set: [version: version, rules: rules]],
            conflict_target: :id
          )

          Kitsulan.Audit.instance!(actor, %{
            kind: "placement.rules_save",
            target_kind: "placement_policy",
            changes: %{"version" => [current, version], "rules" => [nil, length(rules)]}
          })

          %{version: version, rules: with_builtins(rules)}
        end
      end)
      |> tap(fn
        {:ok, _} -> Kitsulan.Cache.invalidate(@policy_key)
        _ -> :ok
      end)
    end
  end

  defp validate(rules) when length(rules) > @max_rules,
    do: {:error, Error.invalid("rules", "не больше #{@max_rules} правил")}

  defp validate(rules) do
    rules
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {rule, index}, {:ok, done} ->
      case check(rule, "rules[#{index}]") do
        {:ok, rule} -> {:cont, {:ok, [rule | done]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, done} ->
        done = Enum.reverse(done)

        builtins =
          for(%{"builtin" => b} when is_binary(b) <- done, do: b) |> Enum.sort()

        if builtins == ["default", "instance_admin"],
          do: {:ok, done},
          else:
            {:error, Error.invalid("rules", "встроенные правила нельзя удалить или повторить")}

      error ->
        error
    end
  end

  defp check(rule, field) do
    builtin = rule["builtin"]
    title = String.trim(rule["title"] || "")
    place = {rule["guild_id"] || 0, rule["role_id"] || 0, rule["channel_id"] || 0}

    cond do
      builtin not in [nil, "default", "instance_admin"] ->
        {:error, Error.invalid(field <> ".builtin", "неизвестное встроенное правило")}

      title == "" or String.length(title) > @max_title ->
        {:error, Error.invalid(field <> ".title", "название — от 1 до #{@max_title} символов")}

      builtin != nil and (place != {0, 0, 0} or (rule["size_above"] || 0) != 0) ->
        {:error, Error.invalid(field, "условия встроенного правила не меняются")}

      match?({0, role, channel} when role != 0 or channel != 0, place) ->
        {:error,
         Error.invalid(field <> ".guild_id", "роль и канал — только вместе с сообществом")}

      match?({_, role, channel} when role != 0 and channel != 0, place) ->
        {:error, Error.invalid(field, "правило — для роли или для канала, не для обоих сразу")}

      rule["keep"] not in @keeps ->
        {:error, Error.invalid(field <> ".keep", "что делать с файлом — не задано")}

      rule["keep"] == "days" and rule["keep_days"] not in 1..3650 ->
        {:error, Error.invalid(field <> ".keep_days", "срок — от 1 до 3650 дней")}

      rule["healthy_people"] not in 1..10 ->
        {:error, Error.invalid(field <> ".healthy_people", "рой здоров — от 1 до 10 человек")}

      true ->
        {:ok,
         %{
           "id" => builtin_id(builtin) || nonzero(rule["id"]) || Snowflake.next_id(),
           "builtin" => builtin,
           "title" => title,
           "guild_id" => elem(place, 0),
           "role_id" => elem(place, 1),
           "channel_id" => elem(place, 2),
           "size_above" => rule["size_above"] || 0,
           "keep" => rule["keep"],
           "keep_days" => if(rule["keep"] == "days", do: rule["keep_days"], else: 0),
           "healthy_people" => rule["healthy_people"],
           "outside_quota" => rule["outside_quota"] == true
         }}
    end
  end

  defp builtin_id(nil), do: nil
  defp builtin_id(builtin), do: Enum.find(@builtins, &(&1["builtin"] == builtin))["id"]

  defp nonzero(0), do: nil
  defp nonzero(id), do: id

  # --- Выбор правила (Р246) ---

  @doc """
  Как держать большие файлы, которые `user` прикрепляет в канале `channel_id` сообщества `guild_id`
  (0 — личный канал): функция размера → итог правила. Правила и роли отправителя читаются один раз.
  """
  @spec decider(Identity.User.t(), non_neg_integer(), non_neg_integer(), integer()) ::
          (non_neg_integer() -> decision())
  def decider(user, guild_id, channel_id, now \\ System.system_time(:second)) do
    rules = get().rules
    admin? = Identity.admin?(user)
    roles = role_positions(guild_id, user.id)
    fn size -> decide(rules, admin?, guild_id, channel_id, roles, size, now) end
  end

  # Вебхук не наследует роли и привилегии создателя.
  def webhook_decider(guild_id, channel_id) do
    rules = get().rules
    now = System.system_time(:second)
    fn size -> decide(rules, false, guild_id, channel_id, %{}, size, now) end
  end

  @doc "Срок, который получает откреплённый файл без своего: как у правила «по умолчанию» сейчас."
  @spec default_until() :: integer()
  def default_until do
    rule = Enum.find(get().rules, &(&1["builtin"] == "default"))

    System.system_time(:second) +
      if(rule["keep"] == "days", do: rule["keep_days"] * 86_400, else: 0)
  end

  defp decide(rules, admin?, guild_id, channel_id, roles, size, now) do
    plain = &is_nil(&1["builtin"])

    levels = [
      if(admin?, do: fn rule -> rule["builtin"] == "instance_admin" end),
      fn rule -> plain.(rule) and channel_id != 0 and rule["channel_id"] == channel_id end,
      :roles,
      fn rule ->
        plain.(rule) and guild_id != 0 and rule["guild_id"] == guild_id and rule["role_id"] == 0 and
          rule["channel_id"] == 0
      end,
      fn rule -> plain.(rule) and rule["guild_id"] == 0 end,
      fn rule -> rule["builtin"] == "default" end
    ]

    levels
    |> Enum.reject(&is_nil/1)
    |> Enum.find_value(fn
      :roles -> best_role_rule(rules, guild_id, roles, size)
      level -> rules |> Enum.filter(&(level.(&1) and fits?(&1, size))) |> most_specific()
    end)
    |> outcome(now)
  end

  # Правило самой высокой роли отправителя; у роли — с условием размера важнее.
  defp best_role_rule(_rules, 0, _roles, _size), do: nil

  defp best_role_rule(rules, guild_id, roles, size) do
    rules
    |> Enum.filter(fn rule ->
      is_nil(rule["builtin"]) and rule["guild_id"] == guild_id and
        Map.has_key?(roles, rule["role_id"]) and
        fits?(rule, size)
    end)
    |> Enum.group_by(&roles[&1["role_id"]])
    |> Enum.max_by(fn {position, _} -> position end, fn -> nil end)
    |> case do
      nil -> nil
      {_position, candidates} -> most_specific(candidates)
    end
  end

  defp fits?(rule, size), do: size > (rule["size_above"] || 0)

  # С условием размера — важнее; из нескольких — с большим порогом; при равенстве — первое в списке.
  defp most_specific([]), do: nil
  defp most_specific(candidates), do: Enum.max_by(candidates, &(&1["size_above"] || 0))

  defp outcome(rule, now) do
    keep =
      case rule["keep"] do
        "forever" -> :pin
        "days" -> {:until, now + rule["keep_days"] * 86_400}
        "until_swarm_healthy" -> {:until, now}
      end

    %{
      keep: keep,
      healthy: rule["healthy_people"],
      outside_quota: rule["keep"] == "forever" or rule["outside_quota"] == true,
      rule_id: rule["id"]
    }
  end

  # Роли отправителя в сообществе — номер роли → её место в иерархии.
  defp role_positions(0, _user_id), do: %{}

  defp role_positions(guild_id, user_id) do
    case Server.run(guild_id, {__MODULE__, :role_positions_command, [user_id]}) do
      {:ok, roles} -> Map.reject(roles, fn {_, position} -> is_nil(position) end)
      _ -> %{}
    end
  end

  @doc false
  # Команда процесса сообщества (`Kitsulan.Command`): роли человека и их места.
  def role_positions_command(state, user_id) do
    roles =
      case state.members[user_id] do
        nil -> %{}
        member -> Map.new(member.role_ids, &{&1, state.roles[&1] && state.roles[&1].position})
      end

    {:ok, roles, state, []}
  end
end
