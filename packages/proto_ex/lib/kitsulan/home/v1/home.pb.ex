defmodule Kitsulan.Home.V1.HomeBlockWidth do
  @moduledoc """
  На широком экране «половина» встаёт рядом с соседней половиной; на узком —
  всё в одну колонку.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.home.v1.HomeBlockWidth",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :HOME_BLOCK_WIDTH_UNSPECIFIED, 0
  field :HOME_BLOCK_WIDTH_FULL, 1
  field :HOME_BLOCK_WIDTH_HALF, 2
end

defmodule Kitsulan.Home.V1.HomeAudience do
  @moduledoc """
  Кому показывать блок (Р115): новичок — пока не нажал «Понятно».
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.home.v1.HomeAudience",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :HOME_AUDIENCE_UNSPECIFIED, 0
  field :HOME_AUDIENCE_EVERYONE, 1
  field :HOME_AUDIENCE_NEWCOMERS, 2
end

defmodule Kitsulan.Home.V1.HomePage do
  @moduledoc """
  Страница целиком. Пределы: 64 КиБ закодированной, 50 блоков, 25
  закреплённых сообществ и 5 встроенных страниц на всю страницу.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomePage",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blocks, 1, repeated: true, type: Kitsulan.Home.V1.HomeBlock
  field :notice, 2, type: Kitsulan.Home.V1.HomeNotice
end

defmodule Kitsulan.Home.V1.HomeBlock do
  @moduledoc """
  Блок страницы (Р116): порядок — порядок в `HomePage.blocks`.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeBlock",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :kind, 0

  field :id, 1, type: :fixed64
  field :width, 2, type: Kitsulan.Home.V1.HomeBlockWidth, enum: true
  field :audience, 3, type: Kitsulan.Home.V1.HomeAudience, enum: true
  field :text, 10, type: Kitsulan.Home.V1.HomeText, oneof: 0
  field :links, 11, type: Kitsulan.Home.V1.HomeLinks, oneof: 0
  field :communities, 12, type: Kitsulan.Home.V1.HomeCommunities, oneof: 0
  field :embed, 13, type: Kitsulan.Home.V1.HomeEmbed, oneof: 0
end

defmodule Kitsulan.Home.V1.HomeText do
  @moduledoc """
  Markdown, как в сообщениях; до 4000 символов.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeText",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :markdown, 1, type: :string
end

defmodule Kitsulan.Home.V1.HomeLinks do
  @moduledoc """
  До 20 ссылок; адрес — только http(s), до 2000 символов; подпись — до 100.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeLinks",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :links, 1, repeated: true, type: Kitsulan.Home.V1.HomeLink
end

defmodule Kitsulan.Home.V1.HomeLink do
  use Protobuf,
    full_name: "kitsulan.home.v1.HomeLink",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :title, 1, type: :string
  field :url, 2, type: :string
end

defmodule Kitsulan.Home.V1.HomeCommunities do
  @moduledoc """
  Закреплённые сообщества (Р114): карточки и вступление — `GetHomeLive` и
  `JoinGuildFromHome` (Ш5.4а, часть 2).
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeCommunities",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :communities, 1, repeated: true, type: Kitsulan.Home.V1.CommunityRef
end

defmodule Kitsulan.Home.V1.CommunityRef do
  @moduledoc """
  Сообщество — пара (инстанс, id), как `identity.v1.UserHome` (Р121): пустой
  ключ — этот инстанс. Сообщества других инстансов — веха 2 (Р95), пока
  правка их отклоняет.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.CommunityRef",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :instance_key, 1, type: :bytes, json_name: "instanceKey"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Home.V1.HomeEmbed do
  @moduledoc """
  Встроенная страница (Ш5.4б, Р117, Р118): чужое веб-приложение в рамке
  главной. Клиент загружает её только по щелчку человека, показав домен; рамка
  — в песочнице без перехода всего окна, без камеры, микрофона, геолокации и
  `Referer`, подписана «содержимое стороннего сайта». Страницу с домена
  клиента или инстанса клиент не загружает, через ядро она не идёт.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeEmbed",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :url, 1, type: :string
  field :title, 2, type: :string
  field :height, 3, type: :uint32
end

defmodule Kitsulan.Home.V1.HomeNotice do
  @moduledoc """
  Срочное объявление — полоса над клиентом (Р116).
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeNotice",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :text, 2, type: :string
  field :starts_at_ms, 3, type: :int64, json_name: "startsAtMs"
  field :ends_at_ms, 4, type: :int64, json_name: "endsAtMs"
end

defmodule Kitsulan.Home.V1.HomeState do
  @moduledoc """
  Страница и её версия: подробность отказа `UpdateInstanceHome`.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeState",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :version, 1, type: :uint64
  field :page, 2, type: Kitsulan.Home.V1.HomePage
end

defmodule Kitsulan.Home.V1.UpdateInstanceHomeRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.UpdateInstanceHomeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :expected_version, 1, type: :uint64, json_name: "expectedVersion"
  field :page, 2, type: Kitsulan.Home.V1.HomePage
end

defmodule Kitsulan.Home.V1.UpdateInstanceHomeResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.UpdateInstanceHomeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :version, 1, type: :uint64
  field :page, 2, type: Kitsulan.Home.V1.HomePage
end

defmodule Kitsulan.Home.V1.GetHomeLiveRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.GetHomeLiveRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Home.V1.GetHomeLiveResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.GetHomeLiveResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :cards, 1, repeated: true, type: Kitsulan.Home.V1.HomeCard
  field :refresh_after_ms, 2, type: :uint32, json_name: "refreshAfterMs"
end

defmodule Kitsulan.Home.V1.HomeCard do
  @moduledoc """
  Карточка закреплённого сообщества.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeCard",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :community, 1, type: Kitsulan.Home.V1.CommunityRef
  field :preview, 2, type: Kitsulan.Guild.V1.GuildPreview
  field :member, 3, type: :bool
  field :joinable, 4, type: :bool
end

defmodule Kitsulan.Home.V1.JoinGuildFromHomeRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.JoinGuildFromHomeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Home.V1.JoinGuildFromHomeResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.JoinGuildFromHomeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Home.V1.AckHomeRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.AckHomeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :seen_version, 1, type: :uint64, json_name: "seenVersion"
  field :dismiss_welcome, 2, type: :bool, json_name: "dismissWelcome"
end

defmodule Kitsulan.Home.V1.AckHomeResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.AckHomeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :seen_version, 1, type: :uint64, json_name: "seenVersion"
  field :welcome_dismissed, 2, type: :bool, json_name: "welcomeDismissed"
end
