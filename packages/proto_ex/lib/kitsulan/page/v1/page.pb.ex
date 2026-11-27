defmodule Kitsulan.Page.V1.BlockWidth do
  @moduledoc """
  На широком экране «половина» встаёт рядом с соседней половиной; на узком —
  всё в одну колонку.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.page.v1.BlockWidth",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :BLOCK_WIDTH_UNSPECIFIED, 0
  field :BLOCK_WIDTH_FULL, 1
  field :BLOCK_WIDTH_HALF, 2
end

defmodule Kitsulan.Page.V1.Audience do
  @moduledoc """
  Кому показывать блок (Р115): новичок — пока не нажал «Понятно».
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.page.v1.Audience",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :AUDIENCE_UNSPECIFIED, 0
  field :AUDIENCE_EVERYONE, 1
  field :AUDIENCE_NEWCOMERS, 2
end

defmodule Kitsulan.Page.V1.Page do
  @moduledoc """
  Страница целиком.
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.Page",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blocks, 1, repeated: true, type: Kitsulan.Page.V1.Block
  field :notice, 2, type: Kitsulan.Page.V1.Notice
end

defmodule Kitsulan.Page.V1.Block do
  @moduledoc """
  Блок страницы (Р116): порядок — порядок в `Page.blocks`.
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.Block",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :kind, 0

  field :id, 1, type: :fixed64
  field :width, 2, type: Kitsulan.Page.V1.BlockWidth, enum: true
  field :audience, 3, type: Kitsulan.Page.V1.Audience, enum: true
  field :text, 10, type: Kitsulan.Page.V1.TextBlock, oneof: 0
  field :links, 11, type: Kitsulan.Page.V1.LinksBlock, oneof: 0
  field :communities, 12, type: Kitsulan.Page.V1.CommunitiesBlock, oneof: 0
  field :embed, 13, type: Kitsulan.Page.V1.EmbedBlock, oneof: 0

  field :live_channels, 14,
    type: Kitsulan.Page.V1.LiveChannelsBlock,
    json_name: "liveChannels",
    oneof: 0

  field :members, 15, type: Kitsulan.Page.V1.MembersBlock, oneof: 0
end

defmodule Kitsulan.Page.V1.TextBlock do
  @moduledoc """
  Markdown, как в сообщениях; до 4000 символов.
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.TextBlock",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :markdown, 1, type: :string
end

defmodule Kitsulan.Page.V1.LinksBlock do
  @moduledoc """
  До 20 ссылок; адрес — только http(s), до 2000 символов; подпись — до 100.
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.LinksBlock",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :links, 1, repeated: true, type: Kitsulan.Page.V1.Link
end

defmodule Kitsulan.Page.V1.Link do
  use Protobuf,
    full_name: "kitsulan.page.v1.Link",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :title, 1, type: :string
  field :url, 2, type: :string
end

defmodule Kitsulan.Page.V1.CommunitiesBlock do
  @moduledoc """
  Закреплённые сообщества главной (Р114): карточки и вступление —
  `home.v1.GetHomeLive` и `JoinGuildFromHome`.
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.CommunitiesBlock",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :communities, 1, repeated: true, type: Kitsulan.Page.V1.CommunityRef
end

defmodule Kitsulan.Page.V1.CommunityRef do
  @moduledoc """
  Сообщество — пара (инстанс, id), как `identity.v1.UserHome` (Р121): пустой
  ключ — этот инстанс. Сообщества других инстансов — веха 2 (Р95), пока
  правка их отклоняет.
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.CommunityRef",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :instance_key, 1, type: :bytes, json_name: "instanceKey"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Page.V1.EmbedBlock do
  @moduledoc """
  Встроенная страница (Ш5.4б, Р117, Р118): чужое веб-приложение в рамке.
  Клиент загружает её только по щелчку человека, показав домен; рамка — в
  песочнице без перехода всего окна, без камеры, микрофона, геолокации и
  `Referer`, подписана «содержимое стороннего сайта». Страницу с домена
  клиента или инстанса клиент не загружает, через ядро она не идёт.
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.EmbedBlock",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :url, 1, type: :string
  field :title, 2, type: :string
  field :height, 3, type: :uint32
end

defmodule Kitsulan.Page.V1.LiveChannelsBlock do
  @moduledoc """
  Живые каналы лобби (Р171): текстовые каналы с последними сообщениями,
  свежие первыми. Собирает клиент из голов каналов — без запроса; каждый видит
  только свои каналы.
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.LiveChannelsBlock",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :limit, 1, type: :uint32
end

defmodule Kitsulan.Page.V1.MembersBlock do
  @moduledoc """
  Участники лобби (Р171): всего и в сети — из `gateway.v1.GuildSync`.
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.MembersBlock",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Page.V1.Notice do
  @moduledoc """
  Срочное объявление — полоса над клиентом (Р116).
  """

  use Protobuf,
    full_name: "kitsulan.page.v1.Notice",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :text, 2, type: :string
  field :starts_at_ms, 3, type: :int64, json_name: "startsAtMs"
  field :ends_at_ms, 4, type: :int64, json_name: "endsAtMs"
end
