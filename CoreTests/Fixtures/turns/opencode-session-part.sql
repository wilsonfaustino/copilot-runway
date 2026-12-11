-- Since 2026-11-24, OpenCode writes tool calls to session_part. Older messages in the same database keep them inline in data.content.
CREATE TABLE session_message (
  id text PRIMARY KEY,
  session_id text NOT NULL,
  type text NOT NULL,
  seq integer NOT NULL,
  time_created integer NOT NULL,
  time_updated integer NOT NULL,
  data text NOT NULL
);
CREATE TABLE session_part (
  message_id text NOT NULL REFERENCES session_message(id),
  session_id text NOT NULL,
  ordinal integer NOT NULL,
  type text NOT NULL,
  call_id text,
  time_created integer NOT NULL,
  time_updated integer NOT NULL,
  data text NOT NULL,
  PRIMARY KEY (message_id, ordinal)
);
-- 01:00, inline read before the cutover, no session_part rows.
INSERT INTO session_message VALUES ('msg_inline_1', 'ses_part', 'user', 1, 1791334800000, 1791334800000,
  '{"time":{"created":1791334800000},"text":"Synthetic prompt.","files":[],"agents":[]}');
INSERT INTO session_message VALUES ('msg_inline_2', 'ses_part', 'assistant', 2, 1791334801000, 1791334801000,
  '{"time":{"created":1791334801000},"agent":"build","model":{"id":"gpt-6-luna","providerID":"github-copilot"},"content":[{"type":"text","text":"Synthetic answer."},{"type":"tool","id":"tool_1","name":"read","executed":true,"state":{"status":"completed","input":{"path":"/p/a.swift"}},"time":{"created":0}}],"finish":"stop","cost":0,"tokens":{"input":100,"output":10,"reasoning":0,"cache":{"read":0,"write":0}}}');
-- 02:00, read, edit and apply_patch in session_part only. The edit row is inserted before the read row, ordinal sets the order.
-- apply_patch has no input path, so its paths come from metadata.files, in order.
INSERT INTO session_message VALUES ('msg_part_1', 'ses_part', 'user', 3, 1791338400000, 1791338400000,
  '{"time":{"created":1791338400000},"text":"Synthetic prompt.","files":[],"agents":[]}');
INSERT INTO session_message VALUES ('msg_part_2', 'ses_part', 'assistant', 4, 1791338401000, 1791338401000,
  '{"time":{"created":1791338401000},"agent":"build","model":{"id":"gpt-6-luna","providerID":"github-copilot"},"finish":"stop","cost":0,"tokens":{"input":100,"output":10,"reasoning":0,"cache":{"read":0,"write":0}}}');
INSERT INTO session_part VALUES ('msg_part_2', 'ses_part', 0, 'text', NULL, 1791338401000, 1791338401000,
  '{"type":"text","text":"Synthetic answer."}');
INSERT INTO session_part VALUES ('msg_part_2', 'ses_part', 2, 'tool', 'call_3', 1791338401000, 1791338401000,
  '{"type":"tool","id":"tool_3","name":"edit","state":{"status":"completed","input":{"path":"/p/b.swift"},"metadata":{"files":[{"file":"/p/b.swift","patch":"Synthetic patch."}]}}}');
INSERT INTO session_part VALUES ('msg_part_2', 'ses_part', 1, 'tool', 'call_2', 1791338401000, 1791338401000,
  '{"type":"tool","id":"tool_2","name":"read","state":{"status":"completed","input":{"path":"/p/b.swift"}}}');
INSERT INTO session_part VALUES ('msg_part_2', 'ses_part', 3, 'tool', 'call_4', 1791338401000, 1791338401000,
  '{"type":"tool","id":"tool_4","name":"apply_patch","state":{"status":"completed","input":{"patchText":"Synthetic patch."},"metadata":{"files":[{"file":"/p/c.swift"},{"file":"/p/d.swift"}]}}}');
