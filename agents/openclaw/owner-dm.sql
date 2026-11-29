-- Only a boolean leaves the relay. Inputs are public keys and the selected channel UUID.
BEGIN READ ONLY;
SELECT EXISTS (
    SELECT 1 FROM channels c
    JOIN channel_members m ON m.channel_id = c.id AND m.removed_at IS NULL
    WHERE c.id = :'dm'::uuid AND c.channel_type = 'dm'
      AND c.visibility = 'private' AND c.archived_at IS NULL
    GROUP BY c.id
    HAVING count(*) = 2
       AND count(*) FILTER (WHERE m.pubkey = decode(:'owner', 'hex')) = 1
       AND count(*) FILTER (WHERE m.pubkey = decode(:'bot', 'hex')) = 1
);
ROLLBACK;
