defmodule KitsulanWeb.Rpc.Limits do
  @moduledoc """
  Пределы частоты. `check/3` — команды, которые можно перебирать: вход,
  восстановление, регистрация, настройка инстанса, подтверждение паролем;
  ключи — по адресу клиента и по имени пользователя, срабатывает первый
  исчерпанный. `command/2` — изменяющие команды человека (Р150).

  Адрес — `conn.remote_ip`. За обратным прокси нужен его заголовок с
  настоящим адресом — это часть стратегии TLS к Ш9.
  """

  alias Kitsulan.{Error, RateLimit}

  @minute 60_000

  # {попыток, окно} на адрес и на имя пользователя.
  @rules %{
    login: {20, 10},
    sso_start: {12, nil},
    sso_finish: {25, 10},
    email_target: {nil, 2},
    email_send: {5, 2},
    email_confirm: {12, 5},
    # Второй шаг входа (Ш5.5а): по адресу; перебор кода по человеку держит пауза TOTP (Р151).
    second_factor: {20, nil},
    recover: {10, 5},
    register: {10, nil},
    setup: {10, nil},
    regenerate_codes: {nil, 5},
    change_password: {nil, 5},
    # Включить и выключить код из приложения: опечатки в коде тоже считаются.
    totp: {nil, 10},
    transfer_ownership: {nil, 5},
    # Вход с другого устройства (Ш5.5): просьбы — по адресу; опрос — раз в пару секунд, с запасом
    # на несколько устройств за одним адресом; сведения, подтверждение и отказ — по адресу и по
    # человеку (код — ~59 бит, перебор и так бесполезен).
    handoff_start: {10, nil},
    handoff_poll: {120, nil},
    handoff_code: {20, 10},
    unified_push: {15, 5},
    # Passkey (Ш5.5): вход — по адресу (вызов годится один раз, подпись не перебрать); свои ключи —
    # по человеку.
    passkey_login: {30, nil},
    passkey_manage: {nil, 10},
    # Ответ ключа через ядро (Р334): просьбы и опрос — как у входа с другого устройства; сведения и
    # ответ страницы — по адресу (код — ~59 бит, перебор и так бесполезен).
    passkey_relay_start: {10, nil},
    passkey_relay_poll: {120, nil},
    passkey_relay_code: {20, nil},
    # Короткие ссылки (Р340): открытие `/d/<код>` и `/s/<адрес>` — по адресу, против перебора;
    # разворачивание ссылок в сообщениях — по человеку, с запасом на канал, полный ссылок.
    link_open: {60, nil},
    short_link_resolve: {nil, 120},
    begin_domain: {nil, 15},
    verify_domain: {nil, 15},
    gif_search: {nil, 60},
    share_theme: {nil, 20},
    # Превью показа экрана (Ш7г): клиент шлёт кадр раз в несколько секунд, на старте — чаще.
    stream_preview: {nil, 60},
    broadcast_view: {nil, 180},
    # Журнал зашифрованного звонка (Ш7д): на каждый блок — по две рассылки сверки от участника,
    # блоки — вход и уборка ушедших; с запасом на шумный звонок.
    call_chain: {nil, 600}
  }

  # Изменяющие команды человека (Р150): {в среднем, за мс, подряд до}.
  # Сообщения — с запасом на досылку офлайн-очереди; числа уточнит замер.
  @commands [messages: {10, 10_000, 30}, changes: {60, 60_000, 60}]

  @doc """
  Предел изменяющих команд человека — общий для вызова по HTTP и мутации по
  шлюзу (`rpc ..., limit:`). Числа — `config :kitsulan, :command_limits`.
  """
  @spec command(:messages | :changes | :none, non_neg_integer()) :: :ok | {:error, Error.t()}
  def command(:none, _user_id), do: :ok

  def command(kind, user_id) do
    {count, per_ms, burst} =
      Application.get_env(:kitsulan, :command_limits, @commands) |> Keyword.fetch!(kind)

    case RateLimit.allow({:command, kind, user_id}, count, per_ms, burst) do
      :ok ->
        :ok

      {:error, retry_after_ms} ->
        {:error,
         Error.new(:rate_limited, "слишком часто, повторите позже",
           reason: :too_frequent,
           retry_after_ms: retry_after_ms,
           rate_limit_scope: :command
         )}
    end
  end

  # Создание коротких ссылок (Р340): {в среднем, за мс, подряд до}.
  @short_links {30, 3_600_000, 10}

  @doc """
  Предел создания коротких ссылок человеком (Р340): 30 в час, подряд до 10. Числа —
  `config :kitsulan, :short_link_limits`.
  """
  @spec short_links(non_neg_integer()) :: :ok | {:error, Error.t()}
  def short_links(user_id) do
    {count, per_ms, burst} = Application.get_env(:kitsulan, :short_link_limits, @short_links)

    case RateLimit.allow({:short_links, user_id}, count, per_ms, burst) do
      :ok ->
        :ok

      {:error, retry_after_ms} ->
        {:error,
         Error.new(:rate_limited, "слишком много коротких ссылок, повторите позже",
           reason: :too_frequent,
           retry_after_ms: retry_after_ms,
           rate_limit_scope: :command
         )}
    end
  end

  # Защитные пределы — подбор пароля, кодов и секретов (Р343): одно окно на весь кластер ядра, иначе
  # на N узлах попыток было бы в N раз больше. Остальные — на узле.
  @shared ~w(sso_start sso_finish email_target email_send email_confirm login second_factor recover setup change_password regenerate_codes totp
             transfer_ownership passkey_login handoff_code passkey_relay_code unified_push)a

  @doc "`:ok` или ошибка RATE_LIMITED с `retry_after_ms`."
  @spec check(atom(), String.t(), String.t() | nil) :: :ok | {:error, Error.t()}
  def check(action, remote_ip, subject \\ nil) do
    {per_ip, per_subject} = Map.fetch!(@rules, action)
    shared? = action in @shared

    with :ok <- hit({action, :ip, remote_ip}, per_ip, shared?),
         :ok <- hit({action, :subject, subject}, if(subject, do: per_subject), shared?) do
      :ok
    end
  end

  defp hit(_key, nil, _shared?), do: :ok

  defp hit(key, limit, shared?) do
    result =
      if shared?,
        do: RateLimit.hit_shared(key, limit, @minute),
        else: RateLimit.hit(key, limit, @minute)

    case result do
      :ok ->
        :ok

      {:error, retry_after_ms} ->
        {:error,
         Error.new(:rate_limited, "слишком много попыток, повторите позже",
           reason: :too_many_attempts,
           retry_after_ms: retry_after_ms,
           rate_limit_scope: :command
         )}
    end
  end
end
