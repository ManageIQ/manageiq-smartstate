require 'db/MiqSqlite/MiqSqlite3'
require 'fileutils'
require 'sqlite3'
require 'tmpdir'

describe MiqSqlite3DB::MiqSqlite3Cell do
  def with_packages(blobs)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "rpmdb.sqlite")
      FileUtils.cp(File.join(__dir__, "rpmdb-empty.sqlite"), path)
      SQLite3::Database.new(path) do |sqlite|
        blobs.each do |blob|
          sqlite.execute("INSERT INTO Packages (blob) VALUES (?)", [SQLite3::Blob.new(blob)])
        end
      end

      db = MiqSqlite3DB::MiqSqlite3.new(path)
      begin
        yield db
      ensure
        db.close
      end
    end
  end

  it "reads local and overflowing RPM records without losing row IDs or padding the last page" do
    bytes = (0..255).to_a.pack("C*")
    blobs = [bytes, bytes * 16, bytes * 40, bytes.reverse]

    with_packages(blobs) do |db|
      rows = []
      db.getTable("Packages").each_row { |row| rows << row }
      expect(rows.map { |row| row["hnum"] }).to eq([1, 2, 3, 4])
      expect(rows.map { |row| row["blob"] }).to eq(blobs)
    end
  end

  it "rejects an incomplete overflow page instead of returning a partial record" do
    with_packages(["x" * 10_240]) do |db|
      allow(db).to receive(:readPage).and_call_original
      allow(db).to receive(:readPage).with(db.npages).and_return(nil)

      packages = db.getTable("Packages")
      expect { packages.each_row {} }.to raise_error(/Incomplete SQLite overflow page/)
    end
  end

  it "retains the complete key of an overflowing index entry" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "index.sqlite")
      value = "abcdefgh" * 500
      root = nil
      SQLite3::Database.new(path) do |sqlite|
        sqlite.execute("PRAGMA page_size = 512")
        sqlite.execute("CREATE TABLE items (name TEXT)")
        sqlite.execute("CREATE INDEX names ON items (name)")
        sqlite.execute("INSERT INTO items VALUES (?)", [value])
        root = sqlite.get_first_value("SELECT rootpage FROM sqlite_master WHERE name = 'names'")
      end

      db = MiqSqlite3DB::MiqSqlite3.new(path)
      begin
        page = MiqSqlite3DB::MiqSqlite3Page.getPage(db, root)
        keys = []
        page.each_cell { |cell| keys << cell.key }
        expect(keys.size).to eq(1)
        expect(keys.first).to end_with(value)
      ensure
        db.close
      end
    end
  end
end
