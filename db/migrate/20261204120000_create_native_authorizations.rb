class CreateNativeAuthorizations < ActiveRecord::Migration[8.1]
  def change
    create_table :native_authorizations do |t|
      t.references :user, null: false, foreign_key: true
      t.string :code_digest, null: false
      t.string :code_challenge, null: false
      t.datetime :expires_at, null: false
      t.datetime :created_at, null: false
    end

    add_index :native_authorizations, :code_digest, unique: true
  end
end
