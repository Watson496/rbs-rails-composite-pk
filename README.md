# 複合主キーモデルで rbs_rails の `id_value*` alias 出力が壊れる

ActiveRecord の複合主キー（`primary_key: [...]`）を使ったモデルに対して [rbs_rails](https://github.com/pocke/rbs_rails)（AR モデルから RBS 型定義を生成する gem）で型を生成すると、`id` カラムも `id` メソッドも持たないはずのそのモデルに `alias id_value id` から始まる 20 行近い alias が rbs に書き出されてしまうケースがある。Steep に通すと alias 先の `id` が見つからずエラーになる。

## 環境

| 項目 | バージョン |
| --- | --- |
| Ruby | 3.3.8 |
| Rails | 8.1.3 |
| rbs_rails | 0.13.1 |
| mysql2 | 0.5.7 |
| MySQL | 8.0 |
| rbs | 4.0.2 |
| steep | 2.0.0 |

## 事象

複合主キーを持つ `OrderItem`（`order_id` + `product_id` を主キーとし、`id` カラムは無い）の rbs を rbs_rails で生成すると、`sig/rbs_rails/app/models/order_item.rbs` に次のようなブロックが現れる。

```rbs
module ::OrderItem::GeneratedAliasAttributeMethods
  include ::OrderItem::GeneratedAttributeMethods

  alias id_value id
  alias id_value= id=
  alias id_value? id?
  alias id_value_changed? id_changed?
  # ... 計 20 行
  alias id_value_for_database id_for_database
end
```

`GeneratedAliasAttributeMethods` は rbs_rails が attribute alias 用に出力するモジュールで、Rails 7.1 で複合主キー対応として導入された `id_value`（主キー値にアクセスするための名称中立な accessor）への alias がここに並んでいる。

しかし `OrderItem` は複合主キーで `id` カラムを持たないため、同じファイル内の `GeneratedAttributeMethods`（実カラム由来の getter/setter が並ぶモジュール）にも `def id` / `def id=` は存在しない。alias は「新しい名前から既存の名前へ」張られるものなので、alias 先（`id` 等）が定義されていないこの状態は不正な型定義であり、Steep に通すと `Cannot find method id` の類のエラーが大量に出る。

## 現象を再現する最小コード

### 主キー列にデフォルト値を割り当てる concern を ApplicationRecord に入れる

```ruby
# app/models/concerns/ulid_generator.rb
module UlidGenerator
  extend ActiveSupport::Concern

  included do
    attribute primary_key, :binary, default: -> { SecureRandom.hex(16) }
  end
end
```

```ruby
# app/models/application_record.rb
class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class

  include UlidGenerator
end
```

### 複合主キーのモデルを定義する

```ruby
# db/migrate/...
create_table :order_items, primary_key: [:order_id, :product_id] do |t|
  t.bigint :order_id, null: false
  t.bigint :product_id, null: false
  t.integer :quantity, null: false, default: 1
  t.timestamps
end

# app/models/order_item.rb
class OrderItem < ApplicationRecord
end
```

`id` カラムを持たず、`order_id` + `product_id` を複合主キーとする `OrderItem`。

## 原因

### 1. concern が ApplicationRecord に phantom `id` 属性を埋め込む

`included do` ブロックは ActiveSupport::Concern の機能で、include された側のクラスコンテキストで評価される。`ApplicationRecord.include UlidGenerator` の時点では `ApplicationRecord` は abstract（実テーブルを持たないモデル）で、その状態で呼ぶと `primary_key` のデフォルト `"id"` が返る。つまり実際に評価される式は次のようになる:

```ruby
attribute "id", :binary, default: -> { SecureRandom.hex(16) }
```

`ActiveRecord::Base.attribute` は **実カラムの有無に関係なく** attribute を登録するメソッド。これにより `ApplicationRecord` に `id` という virtual attribute（実カラムを伴わない attribute）が定義され、すべてのサブクラスに継承される。

### 2. 複合主キーのサブクラスでは attribute と column が乖離する

普通の `id` 主キーを持つモデルでは、virtual attribute の名前と実カラムの名前がたまたま一致してデフォルト値の指定として正しく機能する。一方 `OrderItem` のような複合主キーモデルでは、実カラムには存在しないけれど attribute としては登録されている、という乖離が生じる:

```
attribute_names:        ["order_id", "product_id", "quantity", "created_at", "updated_at", "id"]
columns_hash.key?("id"): false
```

### 3. rbs_rails の判定が attribute_names を見ている

rbs_rails で `id_value*` alias を生成するかどうかは [`lib/rbs_rails/active_record.rb`](https://github.com/pocke/rbs_rails/blob/v0.13.1/lib/rbs_rails/active_record.rb#L648-L649) のここで判定している:

```ruby
attribute_aliases = klass.attribute_aliases.dup
attribute_aliases["id_value"] ||= "id" if klass.attribute_names.include?("id")
```

`attribute_names` は `attribute` で登録されたものを含めて全 attribute 名を返すメソッドで、実カラムだけを知りたいなら `columns_hash` を参照する。ここでは `attribute_names` ベースで判定しているため、phantom `id` を抱えたモデルでも guard が `true` を返し、`id_value*` 系の alias を emit するルートに入ってしまう。

## 動作確認

```bash
docker compose up -d              # MySQL を起動
gem install rails -v 8.1.3        # 未インストールの場合（Ruby 3.2 以上）
bundle install
bundle exec rails db:create db:migrate
bundle exec rake rbs_rails:generate_rbs_for_models
```

`sig/rbs_rails/app/models/order_item.rbs` を開くと、「事象」セクションに示した alias ブロックが出力される。

### Steep で alias 不整合を検出する

生成された rbs を Steep に通すと、alias 先メソッドが見つからないエラーとして検出できる。

```bash
bundle exec rbs collection install     # rbs collection を取得
bundle exec steep check
```

`Steepfile` は `OrderItem` に絞り、`rbs_rails` 同梱の rbs が要求する `forwardable` を明示的に読み込んでいる:

```ruby
target :app do
  signature "sig"
  check "app/models/order_item.rb"

  library "forwardable"

  configure_code_diagnostics(D::Ruby.default)
end
```

実行すると次のような `RBS::UnknownMethodAlias` エラーが出力される:

```
sig/rbs_rails/app/models/order_item.rbs:211:4: [error] Cannot find the original method `id` in `::OrderItem::GeneratedAliasAttributeMethods`
│ Diagnostic ID: RBS::UnknownMethodAlias
│
└     alias id_value id

sig/rbs_rails/app/models/order_item.rbs:217:4: [error] Cannot find the original method `id_changed?` in `::OrderItem`
│ Diagnostic ID: RBS::UnknownMethodAlias
│
└     alias id_value_changed? id_changed?
```

## 参考

- rbs_rails で `id_value` 対応が入った PR: [pocke/rbs_rails#350](https://github.com/pocke/rbs_rails/pull/350)
- Rails 7.1 で `id_value`（composite primary key 対応）が導入された PR: [rails/rails#48275](https://github.com/rails/rails/pull/48275)
