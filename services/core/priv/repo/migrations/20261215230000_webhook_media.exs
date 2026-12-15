defmodule Kitsulan.Repo.Migrations.WebhookMedia do
  use Ecto.Migration

  def up do
    execute """
    CREATE FUNCTION post_webhook(p_channel bigint, p_candidate bigint, p_content text, p_hook bigint, p_name text, p_guild bigint, p_attachments jsonb, p_embeds jsonb)
    RETURNS TABLE (message_id bigint, message_pts bigint)
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
    BEGIN
      SELECT i.message_id, i.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) i;
      INSERT INTO messages (channel_id,id,author_id,content,nonce,mention_everyone,created_pts,kind,webhook,embeds,has_file,has_image,has_video,has_sound,inserted_at)
        VALUES (p_channel,v_id,NULL,p_content,0,false,v_pts,0,jsonb_build_object('id',p_hook,'name',p_name),p_embeds,
          jsonb_array_length(p_attachments) > 0,
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "image/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "video/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "audio/")'), v_at);

        INSERT INTO message_attachments (channel_id, message_id, position, author_id, guild_id, namespace,
            blake3, name, size, mime, width, height, thumbnail, thumbhash, spoiler, sensitive, description,
            held_until, pinned, outside_quota)
        SELECT p_channel, v_id, (a.n - 1)::smallint, NULL, p_guild, a.f->>'ns',
          decode(a.f->>'blake3', 'hex'), coalesce(a.f->>'name', 'file'), (a.f->>'size')::bigint,
          coalesce(a.f->>'mime', ''), coalesce((a.f->>'width')::int, 0),
          coalesce((a.f->>'height')::int, 0),
          CASE WHEN coalesce(a.f->>'thumbnail', '') <> '' THEN decode(a.f->>'thumbnail', 'hex') END,
          coalesce(a.f->>'thumbhash', ''), coalesce((a.f->>'spoiler')::boolean, false), coalesce((a.f->>'sensitive')::boolean, false),
          coalesce(a.f->>'description', ''), to_timestamp((a.f->>'node_until')::bigint),
          coalesce((a.f->>'pinned')::boolean, false), coalesce((a.f->>'outside_quota')::boolean, false)
        FROM jsonb_array_elements(p_attachments) WITH ORDINALITY AS a(f, n);
      INSERT INTO channel_changes(channel_id,pts,op,message_ids,inserted_at)
        VALUES (p_channel,v_pts,1,ARRAY[v_id],v_at);
      RETURN QUERY SELECT v_id,v_pts;
    END $$
    """

    execute "SELECT grant_app_role()"
    release_images("ARRAY['image','thumbnail','author_icon','footer_icon']")
  end

  def down do
    execute "DROP FUNCTION post_webhook(bigint,bigint,text,bigint,text,bigint,jsonb,jsonb)"
    release_images("ARRAY['image']")
  end

  defp release_images(keys) do
    execute """
    CREATE OR REPLACE FUNCTION release_embed_images(p_embeds jsonb) RETURNS void LANGUAGE sql AS $$
      INSERT INTO file_releases (namespace, blake3, pinned, inserted_at)
      SELECT e->k->>'ns', decode(e->k->>'blake3', 'hex'), false, now()
      FROM jsonb_array_elements(p_embeds) e CROSS JOIN unnest(#{keys}) k
      WHERE jsonb_typeof(e->k) = 'object'
    $$
    """
  end
end
