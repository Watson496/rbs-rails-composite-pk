class CreateOrderItems < ActiveRecord::Migration[8.1]
  def change
    create_table :order_items, primary_key: [ :order_id, :product_id ] do |t|
      t.bigint :order_id, null: false
      t.bigint :product_id, null: false
      t.integer :quantity, null: false, default: 1
      t.timestamps
    end
  end
end
