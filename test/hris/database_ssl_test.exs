defmodule Hris.DatabaseSSLTest do
  @moduledoc """
  DATABASE_SSL parsing + provider URL sanitising (deploy pertama
  15 Des 2026, database eksternal bukan Fly Postgres): sslmode /
  channel_binding di URL tidak dipahami Ecto/Postgrex, jadi harus
  dibuang dari URL dan diterjemahkan jadi opsi ssl Repo; env
  DATABASE_SSL menang atas petunjuk URL; typo env raise, tidak
  diam-diam mematikan enkripsi.
  """

  use ExUnit.Case, async: true

  alias Hris.DatabaseSSL

  describe "normalize_url/1" do
    test "URL tanpa query tidak berubah, tanpa petunjuk SSL" do
      url = "ecto://user:pass@db.example.com:5432/hris"
      assert DatabaseSSL.normalize_url(url) == {url, nil}
    end

    test "sslmode=require dibuang dari URL dan berarti enkripsi" do
      assert {clean, :encrypt} =
               DatabaseSSL.normalize_url(
                 "postgres://user:pass@db.example.com/hris?sslmode=require"
               )

      assert clean == "postgres://user:pass@db.example.com/hris"
    end

    test "channel_binding dibuang, parameter lain dipertahankan" do
      assert {clean, :encrypt} =
               DatabaseSSL.normalize_url(
                 "postgres://user:pass@db.example.com/hris" <>
                   "?sslmode=require&channel_binding=require&pool_size=5"
               )

      assert clean == "postgres://user:pass@db.example.com/hris?pool_size=5"
    end

    test "sslmode=verify-full berarti verifikasi penuh" do
      assert {_clean, :verify} =
               DatabaseSSL.normalize_url(
                 "postgres://user:pass@db.example.com/hris?sslmode=verify-full"
               )
    end

    test "sslmode=disable dan ssl=false berarti tanpa SSL" do
      assert {_clean, :off} =
               DatabaseSSL.normalize_url(
                 "postgres://user:pass@db.example.com/hris?sslmode=disable"
               )

      assert {_clean, :off} =
               DatabaseSSL.normalize_url("postgres://user:pass@db.example.com/hris?ssl=false")
    end

    test "spasi/newline dan tanda kutip pembungkus dari dashboard dibersihkan" do
      assert {clean, :encrypt} =
               DatabaseSSL.normalize_url(
                 "  \"postgresql://user.name_1:pass@db.example.my.id:6432/db123?sslmode=require\"\n"
               )

      assert clean == "postgresql://user.name_1:pass@db.example.my.id:6432/db123"
    end

    test "URL tanpa nama database raise dengan pesan jelas" do
      assert_raise ArgumentError, ~r/tidak membawa nama database/, fn ->
        DatabaseSSL.normalize_url("postgresql://user:pass@db.example.com:5432?sslmode=require")
      end
    end

    test "ssl=true berarti enkripsi" do
      assert {_clean, :encrypt} =
               DatabaseSSL.normalize_url("postgres://user:pass@db.example.com/hris?ssl=true")
    end
  end

  describe "options/2" do
    test "env kosong dan URL tanpa petunjuk: tanpa SSL (perilaku lama)" do
      assert DatabaseSSL.options(nil) == []
      assert DatabaseSSL.options(nil, nil) == []
      assert DatabaseSSL.options("", :encrypt) == []
      assert DatabaseSSL.options("false", :encrypt) == []
      assert DatabaseSSL.options("0") == []
    end

    test "env kosong mengikuti petunjuk URL" do
      assert DatabaseSSL.options(nil, :encrypt) == [ssl: [verify: :verify_none]]
      assert DatabaseSSL.options(nil, :off) == []

      assert [ssl: ssl_opts] = DatabaseSSL.options(nil, :verify)
      assert Keyword.fetch!(ssl_opts, :verify) == :verify_peer
    end

    test "env menang atas petunjuk URL" do
      assert DatabaseSSL.options("true", :off) == [ssl: [verify: :verify_none]]
      assert DatabaseSSL.options("1") == [ssl: [verify: :verify_none]]
      assert DatabaseSSL.options(" FALSE ", :verify) == []
    end

    test "\"verify\" memverifikasi sertifikat terhadap CA store sistem" do
      assert [ssl: ssl_opts] = DatabaseSSL.options(" Verify ")
      assert Keyword.fetch!(ssl_opts, :verify) == :verify_peer

      cacerts = Keyword.fetch!(ssl_opts, :cacerts)
      assert is_list(cacerts)
      assert cacerts != []
    end

    test "nilai env tidak dikenal raise, tidak diam-diam tanpa SSL" do
      assert_raise ArgumentError, ~r/DATABASE_SSL tidak dikenal/, fn ->
        DatabaseSSL.options("yes")
      end
    end
  end
end
