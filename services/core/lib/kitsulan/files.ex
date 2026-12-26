defmodule Kitsulan.Files do
  @moduledoc """
  Вложения в Kitsunebi (Ш6а, `docs/contracts/kitsunebi_passport.md`). Байты ядро не
  проксирует: клиент грузит и скачивает их прямо в Kitsunebi по паспортам, которые
  подписывает ключ инстанса (`Kitsulan.Instance.Key`).

  - Загрузка — паспорт `cas:upload` на неймспейс канала с пределом инстанса, 5 минут.
  - Скачивание — билет (Р199): паспорт `cas:download` на весь неймспейс, окно —
    часовая корзина, срок — сутки. Внутри часа билет один и тот же: адреса стабильны,
    кеш браузера попадает. Членство проверяется при выдаче.
  - Ссылки (Р205): отправляя сообщение, ядро ставит ссылку на каждый файл (`attach/3`)
    и получает от Kitsunebi тип, размер и сведения о картинке; удаляя — кладёт снятие
    в очередь `file_releases` той же транзакцией (`release!/1`), а `Files.Releaser`
    доносит его фоном с повторами.
  - Большие файлы (Ш6г, Р227–Р231): ставя ссылку, ядро даёт файлу срок на узле или закреп
    (`Kitsulan.Files.Holds`); снимая ссылку — снимает и закреп.
  - Превью ссылок (Ш6в, Р222): страницу загружает и разбирает Kitsunebi (`preview/2`),
    картинка карточки — файл неймспейса, ссылку на неё ставит ядро, как на вложение.
  - Пересылка (Р351): файл из другого неймспейса ядро ставит в свой копией со ссылкой (`cas:copy`,
    Kitsunebi кладёт её на те же куски) — дальше это обычное вложение.

  Неймспейс: `kitsulan:guild:<id>` — вложения сообщества, `kitsulan:direct:<id>` —
  личного канала (Р25).
  """

  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Instance.Key

  require Logger

  @upload_ttl 300
  @core_ttl 60
  @ticket_bucket 3_600
  @ticket_ttl 86_400
  @max_name 255
  # Описание вложения — как у Fluxer (`MAX_ATTACHMENT_ALT_TEXT_LENGTH`): окно правки не обрежет его
  # раньше ядра.
  @max_description 4096
  # Kitsunebi загружает страницу и картинку — по 10 секунд — и перекодирует картинку.
  @preview_timeout 30_000
  @embed_kinds ~w(link article image)

  @typedoc """
  Как держать большие файлы сообщения на узле (Ш6г, Ш6е): `large` — с какого размера файл большой,
  `decide` — итог правила размещения по размеру файла (`Kitsulan.Files.Placement.decider/4`).
  """
  @type hold :: %{
          large: pos_integer(),
          decide: (non_neg_integer() -> Kitsulan.Files.Placement.decision())
        }

  @doc "Размер для отказа: «512 КиБ», «10 МиБ»."
  @spec size_text(pos_integer()) :: String.t()
  def size_text(bytes) when bytes >= 1024 * 1024, do: "#{div(bytes, 1024 * 1024)} МиБ"
  def size_text(bytes), do: "#{div(bytes, 1024)} КиБ"

  @doc "Предел описания вложения, символов Unicode: при отправке (Р212) и после неё (Р290)."
  @spec max_description() :: pos_integer()
  def max_description, do: @max_description

  @typedoc """
  Вложение из запроса: файл в Kitsunebi и то, что человек о нём сказал (Р212). `from` — неймспейс, откуда
  файл взят (пересылка, Р351): другой — ядро ставит в свой копию (`cas:copy`).
  """
  @type ref :: %{
          required(:blake3) => binary(),
          required(:name) => String.t(),
          required(:spoiler) => boolean(),
          optional(:sensitive) => boolean(),
          required(:description) => String.t(),
          optional(:from) => String.t()
        }

  @doc "Адрес Kitsunebi без `/` в конце; `nil` — вложений на инстансе нет."
  @spec url() :: String.t() | nil
  def url do
    case Application.get_env(:kitsulan, :files_url) do
      url when is_binary(url) and url != "" -> String.trim_trailing(url, "/")
      _ -> nil
    end
  end

  @doc "Готов ли Kitsunebi (`/readyz`, Ш9б): `:off` — вложений на инстансе нет."
  @spec ready(pos_integer()) :: :ok | :off | :unavailable
  def ready(timeout_ms) do
    with true <- url() != nil || :off,
         {:ok, base} <- internal_base(),
         {:ok, %{status: 200}} <-
           Req.get(base <> "/health",
             receive_timeout: timeout_ms,
             connect_options: [timeout: timeout_ms],
             retry: false
           ) do
      :ok
    else
      :off -> :off
      _ -> :unavailable
    end
  end

  @doc """
  Адрес Kitsunebi для запросов самого ядра (ссылки, узел целиком — `Kitsulan.Files.Node`): в
  Compose узел виден ядру по имени сервиса, а не по внешнему адресу.
  """
  @spec internal_base() :: {:ok, String.t()} | {:error, Error.t()}
  def internal_base do
    case Application.get_env(:kitsulan, :files_internal_url) do
      url when is_binary(url) and url != "" -> {:ok, String.trim_trailing(url, "/")}
      _ -> base()
    end
  end

  @doc "Неймспейс канала: сообщества (`guild_id` > 0) или личного."
  @spec namespace(non_neg_integer(), non_neg_integer()) :: String.t()
  def namespace(0, channel_id), do: "kitsulan:direct:#{channel_id}"
  def namespace(guild_id, _channel_id), do: "kitsulan:guild:#{guild_id}"

  @profile_namespace "kitsulan:instance"
  @profile_mimes ~w(image/png image/jpeg image/gif image/webp image/avif)

  @doc """
  Неймспейс аватаров и баннеров (Р22): читает любой человек инстанса (`ticket/2`), загружают по
  паспорту ядра на одну картинку (`upload/3`).
  """
  @spec profile_namespace() :: String.t()
  def profile_namespace, do: @profile_namespace

  @doc """
  Сослаться на загруженную картинку профиля: файл есть, это картинка (`#{Enum.join(@profile_mimes, ", ")}`
  по содержимому — Kitsunebi смотрит сам) и не больше `max_bytes`. Не подошла — ссылка снимается,
  ошибка у поля `field`.
  """
  @spec profile_image(binary(), pos_integer(), String.t()) ::
          {:ok,
           %{width: non_neg_integer() | nil, height: non_neg_integer() | nil, animated: boolean()}}
          | {:error, Error.t()}
  def profile_image(hash, max_bytes, field) do
    with {:ok, base} <- internal_base() do
      case call(base, @profile_namespace, hash, "ref") do
        {:ok, %{"mime" => mime, "size" => size} = info}
        when mime in @profile_mimes and is_integer(size) and size <= max_bytes ->
          # Размеры — из сведений Kitsunebi о картинке: по ним клиент держит пропорции баннера (Р289).
          # Анимации Kitsunebi не делает уменьшенную копию (Р210): разобрана, а копии нет —
          # анимирована (свои эмодзи, Р292).
          meta = info["meta"] || %{}

          {:ok,
           %{
             width: meta["width"],
             height: meta["height"],
             animated: is_integer(meta["width"]) and not Map.has_key?(meta, "preview")
           }}

        {:ok, _other} ->
          unref(@profile_namespace, hash)

          {:error,
           Error.invalid(
             field,
             "картинка png, jpeg, gif, webp или avif не больше #{size_text(max_bytes)}",
             reason: :bad_format,
             params: %{max: max_bytes, unit: :bytes}
           )}

        {:error, %Error{code: :invalid_argument}} ->
          {:error, Error.invalid(field, "картинки нет: загрузите её заново", reason: :not_found)}

        {:error, error} ->
          {:error, error}
      end
    end
  end

  @public_ttl 3600

  @doc """
  Адрес картинки из `kitsulan:instance` для гостя до входа (Р289): с ключом узла гостя на чтение
  всего неймспейса (Р366, `Kitsulan.Files.GuestKey`). Узел ключ не дал — паспорт на чтение ровно
  этого файла (`resource: blake3:…`) на час. Вложений на инстансе нет — `{:error, _}`.
  """
  @spec public_image(binary()) ::
          {:ok, %{url: String.t(), expires_at: integer()}} | {:error, Error.t()}
  def public_image(hash) do
    with {:ok, base} <- base() do
      hex = Base.encode16(hash, case: :lower)

      case Kitsulan.Files.GuestKey.get(base) do
        {:ok, key, exp} ->
          {:ok,
           %{url: "#{blob_url(base, @profile_namespace)}/#{hex}?key=#{key}", expires_at: exp}}

        :error ->
          {:ok, public_image_with_passport(base, hex)}
      end
    end
  end

  # Один паспорт на один объект, без сетевого обмена ключей для всей коллекции.
  def saved_url(uid, %{"ns" => ns, "blake3" => hex}) do
    if base = url() do
      time = div(now(), 60) * 60

      pass =
        sign(%{
          "sub" => Integer.to_string(uid),
          "namespace" => ns,
          "action" => "cas:download",
          "resource" => "blake3:" <> hex,
          "iat" => time,
          "exp" => time + @public_ttl
        })

      "#{blob_url(base, ns)}/#{hex}?passport=#{pass}"
    else
      ""
    end
  end

  def scan_passport(ns, hex) do
    time = now()

    {:ok,
     sign(%{
       "sub" => "core",
       "namespace" => ns,
       "action" => "cas:download",
       "resource" => "blake3:" <> hex,
       "iat" => time,
       "exp" => time + 30
     })}
  end

  defp public_image_with_passport(base, hex) do
    exp = now() + @public_ttl

    passport =
      sign(%{
        "sub" => "guest",
        "namespace" => @profile_namespace,
        "action" => "cas:download",
        "resource" => "blake3:" <> hex,
        "iat" => now(),
        "exp" => exp
      })

    %{url: "#{blob_url(base, @profile_namespace)}/#{hex}?passport=#{passport}", expires_at: exp}
  end

  @doc """
  Адрес файла снимка жалобы для администратора инстанса (Р365): ключ узла (Р366; узел его не дал —
  паспорт) на чтение ровно этого файла (`resource: blake3:…`) в его неймспейсе на час. Файл держит ссылка жалобы, а не доступ администратора к
  каналу. Вложений на инстансе нет — `{:error, _}`.
  """
  @spec admin_download(non_neg_integer(), String.t(), String.t()) ::
          {:ok, String.t()} | {:error, Error.t()}
  def admin_download(admin_id, namespace, hex) do
    with {:ok, base} <- base() do
      now = now()

      claims = %{
        "sub" => Integer.to_string(admin_id),
        "namespace" => namespace,
        "action" => "cas:download",
        "resource" => "blake3:" <> hex,
        "iat" => now,
        "exp" => now + @public_ttl
      }

      # Ключ узла на этот файл (Р366); узел его не дал — паспорт.
      case exchange_key(namespace, claims) do
        {:ok, key, _exp} -> {:ok, "#{blob_url(base, namespace)}/#{hex}?key=#{key}"}
        :error -> {:ok, "#{blob_url(base, namespace)}/#{hex}?passport=#{sign(claims)}"}
      end
    end
  end

  @doc """
  Обменять паспорт с полями `claims` на короткий ключ узла (Р366, `POST /v1/ns/{неймспейс}/key`):
  ключ идёт в адрес вместо паспорта. Только скачивание и пропуск в рой. `:error` — узел недоступен
  или ключей не знает (до Р366): адрес строится с паспортом.
  """
  @spec exchange_key(String.t(), map()) :: {:ok, String.t(), integer()} | :error
  def exchange_key(namespace, claims) do
    with {:ok, base} <- internal_base(),
         {:ok, %{status: 200, body: %{"key" => key, "expires_at" => exp}}}
         when is_binary(key) and is_integer(exp) <-
           Req.post("#{base}/v1/ns/#{namespace}/key",
             headers: [{"kitsunebi-passport", sign(claims)}],
             receive_timeout: 5_000,
             retry: false
           ) do
      {:ok, key, exp}
    else
      other ->
        Logger.warning("kitsunebi key #{namespace}: #{inspect(other, limit: 5)}")
        :error
    end
  end

  @doc "Снять ссылки на картинки профиля — в очередь, в транзакции вызывающего."
  @spec release_profile_images!([binary()]) :: :ok
  def release_profile_images!(hashes) do
    release!(
      for hash <- hashes,
          do: %{"ns" => @profile_namespace, "blake3" => Base.encode16(hash, case: :lower)}
    )
  end

  @doc """
  Паспорт загрузки одного файла не больше `max_bytes`. Диск сервера на исходе (`Kitsulan.Health.Disk`,
  `low`) — отказ `unavailable`: место нужно базе, а без него встанет и чат; сообщения пишутся дальше
  (`docs/REVIEW_db_split.md` § 7). Свой запас перед загрузкой держит и Kitsunebi.
  """
  @spec upload(non_neg_integer(), String.t(), pos_integer()) ::
          {:ok,
           %{
             url: String.t(),
             passport: String.t(),
             max_bytes: pos_integer(),
             expires_at: integer()
           }}
          | {:error, Error.t()}
  def upload(user_id, namespace, max_bytes) do
    with :ok <- disk_room(),
         {:ok, base} <- base() do
      now = now()
      exp = now + @upload_ttl

      passport =
        sign(%{
          "sub" => Integer.to_string(user_id),
          "namespace" => namespace,
          "action" => "cas:upload",
          "max_bytes" => max_bytes,
          "iat" => now,
          "exp" => exp
        })

      {:ok,
       %{
         url: blob_url(base, namespace),
         passport: passport,
         max_bytes: max_bytes,
         expires_at: exp
       }}
    end
  end

  def put_webhook(namespace, path, size) do
    put_stream(namespace, File.stream!(path, 262_144, []), size)
  end

  # Читаем части диапазонами, отдельным пулом от исходящего PUT.
  # При ошибке не отправляем последний блок и не публикуем неполную сборку.
  def join_bot_parts(from_ns, to_ns, parts, size) do
    with {:ok, base} <- internal_base() do
      body =
        Stream.flat_map(parts, fn part ->
          hex = Base.encode16(part.blob, case: :lower)
          url = blob_url(base, from_ns) <> "/" <> hex
          offsets = 0..(part.size - 1)//1_048_576

          Stream.transform(offsets, :crypto.hash_init(:sha256), fn first, ctx ->
            {:ok, token} = scan_passport(from_ns, hex)
            last = min(first + 1_048_575, part.size - 1)
            headers = [{"authorization", "Bearer " <> token}, {"range", "bytes=#{first}-#{last}"}]

            case Req.get(url,
                   headers: headers,
                   connect_options: [timeout: 5000],
                   compressed: false,
                   decode_body: false,
                   redirect: false,
                   retry: false,
                   receive_timeout: 60_000
                 ) do
              {:ok, %{status: status, body: bytes}}
              when status in [200, 206] and byte_size(bytes) == last - first + 1 ->
                next = :crypto.hash_update(ctx, bytes)

                if last == part.size - 1 and :crypto.hash_final(next) != part.checksum,
                  do: raise("invalid part checksum")

                {[bytes], next}

              _ ->
                raise "part unavailable"
            end
          end)
        end)

      put_stream(to_ns, body, size)
    end
  rescue
    _ ->
      {:error,
       Error.new(:unavailable, "Невозможно собрать части файла", reason: :storage_unavailable)}
  end

  defp put_stream(namespace, body, size) do
    with :ok <- disk_room(), {:ok, base} <- internal_base() do
      time = now()

      passport =
        sign(%{
          "sub" => "core",
          "namespace" => namespace,
          "action" => "cas:upload",
          "max_bytes" => size,
          "iat" => time,
          "exp" => time + @upload_ttl
        })

      case Req.put(blob_url(base, namespace),
             body: body,
             headers: [
               {"authorization", "Bearer " <> passport},
               {"content-length", to_string(size)}
             ],
             receive_timeout: 60_000,
             redirect: false,
             retry: false
           ) do
        {:ok, %{status: status, body: %{"blake3" => hex}}}
        when status in [200, 201] and is_binary(hex) and byte_size(hex) == 64 ->
          Base.decode16(hex, case: :lower)

        _ ->
          {:error,
           Error.new(:unavailable, "Не удалось загрузить файл", reason: :storage_unavailable)}
      end
    end
  end

  defp disk_room do
    case Kitsulan.Health.report(:disk) do
      %{status: "low"} ->
        {:error,
         Error.new(
           :unavailable,
           "на сервере кончается место — загрузка файлов временно выключена, сообщения пишутся",
           reason: :disk_low
         )}

      _ ->
        :ok
    end
  end

  @doc """
  Билет на скачивание вложений неймспейса: окно — начало текущего часа, срок — сутки
  от него. Подпись Ed25519 детерминирована, поэтому весь час билет один и тот же.
  """
  @spec ticket(non_neg_integer(), String.t()) ::
          {:ok, %{url: String.t(), passport: String.t(), expires_at: integer()}}
          | {:error, Error.t()}
  def ticket(user_id, namespace),
    do: issue_ticket(user_id, namespace, "*", @ticket_bucket, @ticket_ttl)

  # Клиент начинает продление за час до истечения.
  def file_ticket(user_id, namespace, <<_::256>> = hash) do
    issue_ticket(user_id, namespace, "blake3:" <> Base.encode16(hash, case: :lower), 60, 7200)
  end

  defp issue_ticket(user_id, namespace, resource, window, ttl) do
    with {:ok, base} <- base() do
      bucket = div(now(), window) * window
      exp = bucket + ttl

      passport =
        sign(%{
          "sub" => Integer.to_string(user_id),
          "namespace" => namespace,
          "action" => "cas:download",
          "resource" => resource,
          "iat" => bucket,
          "exp" => exp
        })

      {:ok, %{url: blob_url(base, namespace), passport: passport, expires_at: exp}}
    end
  end

  def swarm_subject(ns, user), do: Key.swarm_alias(:namespace, ns, user)

  @doc "Пропуск одного роя либо билет загрузчика на один объект."
  def swarm_pass(user_id, namespace, scope, epoch) do
    with {:ok, base} <- base() do
      issued = now()
      download = scope["action"] == "cas:download"

      ttl =
        if download,
          do: @ticket_ttl,
          else: Application.get_env(:kitsulan, :swarm_pass_days, 0) * 86_400

      exp = if ttl == 0, do: 0, else: issued + ttl
      lifetime = if exp == 0, do: %{"permanent" => true}, else: %{"exp" => exp}

      identity =
        if download do
          %{"sub" => to_string(user_id)}
        else
          %{
            "sub" => swarm_subject(namespace, user_id),
            "source" => Key.swarm_alias(:resource, scope["resource"], user_id)
          }
        end

      passport =
        scope
        |> Map.merge(identity)
        |> Map.merge(%{
          "namespace" => namespace,
          "epoch" => epoch,
          "iat" => issued
        })
        |> Map.merge(lifetime)
        |> sign()

      {:ok,
       %{
         url: blob_url(base, namespace),
         passport: passport,
         expires_at: exp,
         announce_url: if(download, do: "", else: announce_url(base, namespace, passport))
       }}
    end
  end

  @doc """
  Ссылка ядра на чужой торрент в рое неймспейса (Р357, `cas:track`): `delta` 1 — трекер сводит людей в
  рое, −1 — отпускает (последняя ссылка — рой закрыт). `info_hash` — хеш анонса (20 байтов), `swarm` —
  общий рой гибрида. Зовёт очередь `tracker_ops` (`Kitsulan.Files.Releaser`).
  """
  @spec track(String.t(), binary(), binary(), 1 | -1) :: :ok | {:error, Error.t()}
  def track(namespace, info_hash, swarm, delta) do
    hex = Base.encode16(info_hash, case: :lower)
    now = now()

    with {:ok, base} <- internal_base() do
      passport =
        sign(%{
          "sub" => "core",
          "namespace" => namespace,
          "action" => "cas:track",
          "resource" => "btih:" <> hex,
          "iat" => now,
          "exp" => now + @core_ttl
        })

      action = if delta > 0, do: "ref", else: "unref"

      case Req.post("#{base}/v1/ns/#{namespace}/tracked/#{hex}/#{action}",
             headers: [{"kitsunebi-passport", passport}],
             json: %{swarm: Base.encode16(swarm, case: :lower)},
             receive_timeout: 10_000,
             # Повторяет сама очередь: проход лидера не ждёт недоступный узел.
             retry: false
           ) do
        {:ok, %{status: 200}} ->
          :ok

        other ->
          Logger.warning("kitsunebi tracked #{action}: #{inspect(other)}")

          {:error,
           Error.new(:unavailable, "хранилище файлов недоступно", reason: :storage_unavailable)}
      end
    end
  end

  @doc """
  Сослаться на загруженные файлы сообщения (`t:ref/0`). Возвращает сведения о вложениях для
  сообщения. Не вышло с одним — ссылки на уже отмеченные
  снимаются (через очередь), и ошибка: файла нет (`invalid_argument`) или Kitsunebi
  недоступен (`unavailable`).
  """
  @spec attach(String.t(), [ref()], pos_integer(), hold()) :: {:ok, [map()]} | {:error, Error.t()}
  def attach(_namespace, [], _max, _hold), do: {:ok, []}

  def attach(namespace, refs, max, hold) do
    cond do
      length(refs) > max ->
        {:error,
         Error.invalid("attachments", "не больше #{max} вложений",
           reason: :too_many,
           params: %{max: max}
         )}

      Enum.any?(refs, &(byte_size(&1.blake3) != 32)) ->
        {:error, Error.invalid("attachments.blake3", "32 байта BLAKE3", reason: :bad_format)}

      Enum.any?(refs, &(String.length(&1.description) > @max_description)) ->
        {:error,
         Error.invalid("attachments.description", "не длиннее #{@max_description} символов",
           reason: :too_long,
           params: %{max: @max_description, unit: :chars}
         )}

      true ->
        with {:ok, base} <- internal_base() do
          refs
          |> Enum.reduce_while({:ok, []}, fn ref, {:ok, done} ->
            with {:ok, info} <- take(base, namespace, ref),
                 file = attachment(namespace, ref, info),
                 {:ok, file} <- keep(base, file, hold) do
              {:cont, {:ok, [file | done]}}
            else
              # Ссылка на файл уже стоит, срок — нет: снимается вместе с остальными.
              {:error, error, file} -> {:halt, {:error, error, [file | done]}}
              {:error, error} -> {:halt, {:error, error, done}}
            end
          end)
          |> case do
            {:ok, done} ->
              {:ok, Enum.reverse(done)}

            {:error, error, done} ->
              Repo.transaction(fn -> release!(done) end)
              {:error, error}
          end
        end
    end
  end

  # Файл своего неймспейса — ссылка; из другого (пересылка, Р351) — копия со ссылкой.
  defp take(base, namespace, %{from: from} = ref) when is_binary(from) and from != namespace,
    do: call(base, namespace, ref.blake3, "copy", nil, %{"from" => from})

  defp take(base, namespace, ref), do: call(base, namespace, ref.blake3, "ref")

  @doc """
  Картинка превью из снимка пересылки (Р351) — в неймспейс `namespace`: из другого — копией со ссылкой
  ядра, из своего — ссылкой. Сведения — как у картинки превью, `"ns"` — уже `namespace`.
  """
  @spec copy_image(String.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def copy_image(namespace, %{"ns" => from, "blake3" => hex} = source) do
    with {:ok, base} <- internal_base(),
         {:ok, info} <-
           take(base, namespace, %{blake3: Base.decode16!(hex, case: :lower), from: from}) do
      {:ok, Map.merge(file(namespace, hex, info), Map.take(source, ["sensitive", "media_check"]))}
    end
  end

  @doc """
  Превью ссылки для неймспейса (Ш6в): карточку собирает Kitsunebi, ядро ставит ссылку на её картинку.
  `{:ok, превью}` — строковые ключи, как в `Message.embeds`; `:none` — превью нет, Kitsunebi
  недоступен или отказал. В журнал адрес не пишется: не видно, кто что присылал.
  """
  @spec preview(String.t(), String.t()) :: {:ok, map()} | :none
  def preview(namespace, url) do
    with {:ok, base} <- internal_base(),
         {:ok, card} <- fetch_preview(base, namespace, url, false) do
      embed(base, namespace, url, card)
    else
      _ -> :none
    end
  end

  @doc "Превью страницы с галереей. Каждый файл получает отдельную ссылку, как у одиночной карточки."
  def preview_gallery(namespace, url) do
    deadline = System.monotonic_time(:millisecond) + 35_000

    with {:ok, base} <- internal_base(),
         {:ok, card} <- fetch_preview(base, namespace, url, true) do
      # Старый узел отдаёт только image. У прямой картинки всегда один кадр.
      images =
        case card do
          %{"type" => "image"} -> List.wrap(card["image"])
          %{"images" => [_ | _] = images} -> images
          _ -> List.wrap(card["image"])
        end

      cards =
        images
        |> Enum.filter(
          &match?(%{"blake3" => hex} when is_binary(hex) and byte_size(hex) == 64, &1)
        )
        |> Enum.uniq_by(& &1["blake3"])
        |> Enum.take(20)
        |> Stream.take_while(fn _ -> System.monotonic_time(:millisecond) < deadline end)
        |> Enum.flat_map(fn image ->
          case embed(base, namespace, url, Map.put(card, "image", image)) do
            {:ok, %{"image" => %{} = _file} = item} -> [item]
            _ -> []
          end
        end)

      case cards do
        [] ->
          with {:ok, item} <- embed(base, namespace, url, Map.delete(card, "image")),
               do: {:ok, [item]}

        [first | rest] ->
          {:ok, [first | Enum.map(rest, &Map.take(&1, ~w(url kind image)))]}
      end
    else
      _ -> :none
    end
  end

  defp fetch_preview(base, namespace, url, gallery) do
    now = now()

    passport =
      sign(%{
        "sub" => "core",
        "namespace" => namespace,
        "action" => "cas:preview",
        "resource" => "*",
        "iat" => now,
        "exp" => now + @core_ttl
      })

    request =
      Req.new(
        url: "#{base}/v1/ns/#{namespace}/previews",
        json: %{url: url, gallery: gallery},
        headers: [{"kitsunebi-passport", passport}],
        receive_timeout: @preview_timeout,
        retry: false
      )

    case Req.post(request) do
      {:ok, %{status: 200, body: card}} when is_map(card) ->
        {:ok, card}

      {:ok, %{status: 204}} ->
        :none

      {:ok, %{status: status}} ->
        Logger.warning("kitsunebi preview → #{status}")
        :none

      {:error, reason} ->
        Logger.warning("kitsunebi preview: #{inspect(reason, limit: 3)}")
        :none
    end
  end

  # Карточка Kitsunebi — в превью сообщения; картинка — со ссылкой ядра. Карточка-картинка без
  # картинки — не превью.
  defp embed(base, namespace, url, card) do
    image =
      with %{"blake3" => hex} <- card["image"],
           {:ok, hash} <- Base.decode16(hex, case: :lower),
           {:ok, info} <- call(base, namespace, hash, "ref") do
        file(namespace, hex, info)
      else
        _ -> nil
      end

    kind = if card["type"] in @embed_kinds, do: card["type"], else: "link"

    if kind == "image" and image == nil do
      :none
    else
      {:ok,
       %{
         "url" => url,
         "kind" => kind,
         "title" => text(card["title"]),
         "description" => text(card["description"]),
         "site_name" => text(card["site_name"]),
         "color" => if(is_integer(card["color"]), do: card["color"]),
         "image" => image
       }}
    end
  end

  defp text(value) when is_binary(value), do: value
  defp text(_), do: ""

  # Большой файл — срок на узле или закреп по правилу размещения (Ш6г, Ш6е), порог здоровья роя — ему
  # же; маленький — как есть.
  defp keep(base, %{"size" => size} = file, %{large: large, decide: decide})
       when is_integer(size) and size >= large do
    decision = decide.(size)

    {body, mark} =
      case decision.keep do
        :pin -> {%{pin: true, healthy: decision.healthy}, %{"pinned" => true}}
        {:until, until} -> {%{until: until, healthy: decision.healthy}, %{"node_until" => until}}
      end

    mark = Map.put(mark, "outside_quota", decision.outside_quota)

    case call(base, file["ns"], Base.decode16!(file["blake3"], case: :lower), "hold", body) do
      {:ok, _} -> {:ok, Map.merge(file, mark)}
      {:error, error} -> {:error, error, file}
    end
  end

  defp keep(_base, file, _hold), do: {:ok, file}

  @doc """
  Поставить ссылку на файл неймспейса (Р205) — без сведений для сообщения: ответ узла (`size`,
  `mime`, `meta`). Нет файла — `invalid_argument`.
  """
  @spec reference(String.t(), binary()) :: {:ok, map()} | {:error, Error.t()}
  def reference(namespace, hash) do
    with {:ok, base} <- internal_base(), do: call(base, namespace, hash, "ref")
  end

  @doc """
  Удержание файла на узле (Ш6г): `%{pin: true | false}` — закреп и его снятие (Р229), `%{until:
  unix}` — срок. Ответ узла — `{:ok, %{"on_node" => …}}`: есть ли копия.
  """
  @spec hold(String.t(), binary(), %{pin: boolean()} | %{until: integer()}) ::
          {:ok, map()} | {:error, Error.t()}
  def hold(namespace, hash, change) do
    with {:ok, base} <- internal_base(), do: call(base, namespace, hash, "hold", change)
  end

  @doc "Снять ссылки на вложения — в очередь, в транзакции вызывающего; закреплённые — с закрепом."
  @spec release!([map()]) :: :ok
  def release!(attachments) do
    now = DateTime.utc_now()

    rows =
      for %{"ns" => ns, "blake3" => hex} = file <- attachments,
          {:ok, hash} <- [Base.decode16(hex, case: :lower)],
          do: %{namespace: ns, blake3: hash, pinned: file["pinned"] == true, inserted_at: now}

    if rows != [], do: Repo.insert_all("file_releases", rows)
    :ok
  end

  @doc "Снять одну ссылку сейчас — и закреп, если он был; `:ok` и когда файла уже нет."
  @spec unref(String.t(), binary(), boolean()) :: :ok | {:error, Error.t()}
  def unref(namespace, hash, pinned \\ false) do
    with {:ok, base} <- internal_base(),
         :ok <-
           if(pinned, do: gone_ok(call(base, namespace, hash, "hold", %{pin: false})), else: :ok) do
      gone_ok(call(base, namespace, hash, "unref"))
    end
  end

  defp gone_ok({:ok, _}), do: :ok
  defp gone_ok({:error, %Error{code: :invalid_argument}}), do: :ok
  defp gone_ok(error), do: error

  @doc """
  Подписать ключом инстанса: JWS, EdDSA. `typ` — `JWT` у паспорта, `kitsunebi-release` у указателя
  релиза (Р307, `Kitsulan.Files.Public`): узел по нему не примет одно за другое.
  """
  @spec sign(map(), String.t()) :: String.t()
  def sign(claims, typ \\ "JWT") do
    header = encode(%{"alg" => "EdDSA", "typ" => typ})
    payload = claims |> Map.put("iss", issuer()) |> encode()
    input = header <> "." <> payload
    input <> "." <> Base.url_encode64(Key.sign(input), padding: false)
  end

  @doc "`iss` паспортов этого инстанса: его доверяет Kitsunebi (`KITSUNEBI_TRUSTED_ISSUERS`)."
  @spec issuer() :: String.t()
  def issuer, do: "kitsulan:" <> Base.encode16(Key.public_key(), case: :lower)

  defp attachment(namespace, ref, info) do
    namespace
    |> file(Base.encode16(ref.blake3, case: :lower), info)
    |> Map.merge(%{
      "name" => clean_name(ref.name),
      "spoiler" => ref.spoiler,
      "sensitive" => Map.get(ref, :sensitive, false),
      "media_check" => Map.get(ref, :media_check),
      "description" => String.trim(ref.description)
    })
  end

  # Сведения о файле в Kitsunebi из ответа на ссылку; "ns" и "blake3" — по ним ссылка снимается.
  defp file(namespace, hex, info) do
    meta = info["meta"] || %{}

    %{
      "ns" => namespace,
      "blake3" => hex,
      "size" => info["size"],
      "mime" => info["mime"],
      "width" => meta["width"] || 0,
      "height" => meta["height"] || 0,
      "thumbnail" => meta["preview"] || "",
      "thumbhash" => meta["thumbhash"] || ""
    }
    # Чужой `.torrent` (Р357): сведения — до записи сообщения (`Kitsulan.Messages.Torrents`), в строку
    # вложения не идут.
    |> then(&if(is_map(meta["torrent"]), do: Map.put(&1, "torrent", meta["torrent"]), else: &1))
  end

  # Имя файла — для показа и скачивания: без путей и управляющих символов.
  defp clean_name(name) do
    name
    |> String.replace(~r/[\x00-\x1f\x7f\/\\]/u, "_")
    |> String.trim()
    |> String.slice(0, @max_name)
    |> case do
      "" -> "file"
      clean -> clean
    end
  end

  # `claims` — сверх обычных: `from` у копии (`cas:copy`, Р351).
  defp call(base, namespace, hash, action, body \\ nil, claims \\ %{}) do
    hex = Base.encode16(hash, case: :lower)
    now = now()

    passport =
      %{
        "sub" => "core",
        "namespace" => namespace,
        "action" => "cas:" <> action,
        "resource" => "blake3:" <> hex,
        "iat" => now,
        "exp" => now + @core_ttl
      }
      |> Map.merge(claims)
      |> sign()

    request =
      Req.new(
        url: "#{blob_url(base, namespace)}/#{hex}/#{action}",
        headers: [{"kitsunebi-passport", passport}],
        receive_timeout: 10_000,
        retry: :transient,
        max_retries: 2
      )

    request = if body, do: Req.merge(request, json: body), else: request

    case Req.post(request) do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %{status: 404}} ->
        {:error,
         Error.invalid("attachments.blake3", "файла нет: загрузите его заново",
           reason: :not_found
         )}

      # Копировать нечего (`cas:copy`, Р351): копию узел отпустил, файл — только торрентом (Ш6г).
      {:ok, %{status: 410}} ->
        {:error,
         Error.new(:failed_precondition, "копии файла на сервере уже нет: он только торрентом",
           reason: :node_copy_gone
         )}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("kitsunebi #{action} → #{status}: #{inspect(body)}")

        {:error,
         Error.new(:unavailable, "хранилище файлов отказало", reason: :storage_unavailable)}

      {:error, reason} ->
        Logger.warning("kitsunebi #{action}: #{inspect(reason)}")

        {:error,
         Error.new(:unavailable, "хранилище файлов недоступно", reason: :storage_unavailable)}
    end
  end

  defp base do
    case url() do
      # Не сбой, а состояние инстанса: повтор не поможет (UNAVAILABLE клиент повторял бы сам).
      nil ->
        {:error,
         Error.new(:failed_precondition, "вложений на инстансе нет",
           reason: :attachments_disabled
         )}

      url ->
        {:ok, url}
    end
  end

  # Имя неймспейса — латиница, цифры и `:`; двоеточие в сегменте пути допустимо (RFC 3986).
  # Прямой локальный трекер libtorrent. При наличии пути прокси сохраняем его.
  defp announce_url(base, namespace, passport) do
    root =
      case URI.parse(base) do
        %URI{host: host, path: path}
        when host in ["localhost", "127.0.0.1", "::1"] and path in [nil, "", "/"] ->
          String.trim_trailing(base, "/") <> "/announce"

        _ ->
          base
      end

    "#{root}/v1/ns/#{namespace}/swarm/#{passport}/announce"
  end

  defp blob_url(base, namespace), do: "#{base}/v1/ns/#{namespace}/blob"

  defp encode(map), do: map |> Jason.encode!() |> Base.url_encode64(padding: false)

  defp now, do: System.system_time(:second)
end
