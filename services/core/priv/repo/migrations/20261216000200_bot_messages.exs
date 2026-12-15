defmodule Kitsulan.Repo.Migrations.BotMessages do
  use Ecto.Migration

  # Установка не создаёт членство. Автору-боту не нужен read_states.
  def up do
    execute """
    CREATE FUNCTION post_bot_message(p_channel bigint, p_candidate bigint, p_content text, p_bot bigint)
    RETURNS TABLE (message_id bigint, message_pts bigint)
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
    BEGIN
      PERFORM 1 FROM application_bots b
        JOIN guild_bots i ON i.application_id = b.application_id
        JOIN guild_channels c ON c.guild_id = i.guild_id
        WHERE c.id = p_channel AND c.deleted_at IS NULL AND c.kind IN (1,5)
          AND b.bot_id = p_bot AND i.send AND b.token_hash IS NOT NULL
        FOR SHARE OF b, i;
      IF NOT FOUND THEN RETURN; END IF;
      SELECT issued.message_id, issued.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) issued;
      INSERT INTO messages(channel_id,id,author_id,content,nonce,mention_everyone,created_pts,kind,inserted_at)
        VALUES(p_channel,v_id,p_bot,p_content,0,false,v_pts,0,v_at);
      INSERT INTO channel_changes(channel_id,pts,op,message_ids,inserted_at)
        VALUES(p_channel,v_pts,1,ARRAY[v_id],v_at);
      RETURN QUERY SELECT v_id,v_pts;
    END $$
    """

    execute "SELECT grant_app_role()"
  end

  def down do
    execute "DROP FUNCTION post_bot_message(bigint,bigint,text,bigint)"
  end
end
