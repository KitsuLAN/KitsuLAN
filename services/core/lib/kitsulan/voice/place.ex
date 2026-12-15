defmodule Kitsulan.Voice.Place do
  @moduledoc """
  Место голоса (Ш7, звонки в личных — Р283): процесс, который держит голосовые подключения, —
  сообщество (`Kitsulan.Guilds.Voice`) или личный канал (`Kitsulan.Direct.Voice`). Жизнь
  подключения у них общая (`Kitsulan.Voice.Connections`); место решает, кто войдёт, с какими
  правами, как подключение выглядит и кому его показать.

  Состояние процесса места — структура с полем `voice` (`Kitsulan.Voice.Connections`).
  """

  alias Kitsulan.Voice
  alias Kitsulan.Voice.LiveKit

  @typedoc "Состояние процесса места: структура с полем `voice`."
  @type state :: %{required(:voice) => Kitsulan.Voice.Connections.t(), optional(atom()) => term()}

  @doc "Какое это место: им названа комната LiveKit и учтены подключения человека."
  @callback place(state()) :: Voice.place()

  @doc "Можно ли человеку войти в канал места сейчас (права, пределы канала)."
  @callback enter(state(), user_id :: non_neg_integer(), channel_id :: non_neg_integer()) ::
              :ok | {:error, Voice.reject()}

  @doc "Сколько подключений одного человека может быть в канале сразу (Р369)."
  @callback connection_limit(state(), channel_id :: non_neg_integer()) :: pos_integer()

  @doc """
  Может ли человек быть в канале места: для принятых сверкой и для пересчёта после команд места.
  Пределы канала не в счёт: кто уже внутри, тот внутри.
  """
  @callback admits?(state(), user_id :: non_neg_integer(), channel_id :: non_neg_integer()) ::
              boolean()

  @doc "Права подключения в комнате LiveKit: источники и подписка."
  @callback grant(
              state(),
              user_id :: non_neg_integer(),
              channel_id :: non_neg_integer(),
              connection_id :: non_neg_integer()
            ) ::
              LiveKit.grant()

  @doc "Как подключение видят другие: поля `VoiceState`."
  @callback view(state(), conn :: map()) :: map()

  @doc "Видит ли человек голос этого канала места."
  @callback visible?(state(), viewer :: non_neg_integer(), channel_id :: non_neg_integer()) ::
              boolean()

  @doc """
  Шифруется ли звонок в канале (Ш7д, Р326): вход — только с блоком журнала звонка
  (`Kitsulan.Voice.E2E`).
  """
  @callback e2ee?(state(), channel_id :: non_neg_integer()) :: boolean()

  @doc """
  Узел, закреплённый за каналом (Р341, `Kitsulan.Voice.Nodes`): на нём начинается звонок в пустом
  канале; 0 — «Автоматически».
  """
  @callback voice_node(state(), channel_id :: non_neg_integer()) :: non_neg_integer()

  @doc "Есть ли ещё такой канал: ушедшего из удалённого канала показывают всем."
  @callback channel?(state(), channel_id :: non_neg_integer()) :: boolean()

  @doc """
  Доставить сессиям людей места: `message_for` по id человека даёт сообщение сессии или `nil` —
  ему ничего.
  """
  @callback deliver(state(), message_for :: (non_neg_integer() -> term() | nil)) :: :ok
end
