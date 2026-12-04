# What the native apps use: a browser handoff that gives an app its own session, and structured responses where the
# web client gets HTML.
module Native
  def self.table_name_prefix
    "native_"
  end
end
