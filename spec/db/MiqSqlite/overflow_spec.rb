require 'db/MiqSqlite/MiqSqlite3'
require 'fileutils'
require 'sqlite3'
require 'tmpdir'

describe MiqSqlite3DB::MiqSqlite3Cell do
  def with_packages(blobs)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "rpmdb.sqlite")
      root = nil
      FileUtils.cp(File.join(__dir__, "rpmdb-empty.sqlite"), path)
      SQLite3::Database.new(path) do |sqlite|
        root = sqlite.get_first_value("SELECT rootpage FROM sqlite_master WHERE name = 'Packages'")
        blobs.each do |blob|
          sqlite.execute("INSERT INTO Packages (blob) VALUES (?)", [SQLite3::Blob.new(blob)])
        end
      end

      db = MiqSqlite3DB::MiqSqlite3.new(path)
      begin
        yield db, root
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

  it "reads the rowid without following overflow pages and loads the data only once" do
    blob = "x" * 10_240
    with_packages([blob]) do |db, root|
      page = MiqSqlite3DB::MiqSqlite3Page.getPage(db, root)
      allow(db).to receive(:readPage).and_call_original

      cell = page.enum_for(:each_cell).first
      expect(cell.key).to eq(1)
      expect(db).not_to have_received(:readPage)

      data = cell.data
      expect(data).to end_with(blob)
      expect(db).to have_received(:readPage).twice
      expect(cell.data).to equal(data)
      expect(cell.fields.last["data"]).to eq(blob)
      expect(db).to have_received(:readPage).twice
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

  def with_index(values)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "index.sqlite")
      root = nil
      SQLite3::Database.new(path) do |sqlite|
        sqlite.execute("PRAGMA page_size = 512")
        sqlite.execute("CREATE TABLE items (name TEXT)")
        sqlite.execute("CREATE INDEX names ON items (name)")
        values.each { |value| sqlite.execute("INSERT INTO items VALUES (?)", [value]) }
        root = sqlite.get_first_value("SELECT rootpage FROM sqlite_master WHERE name = 'names'")
      end

      db = MiqSqlite3DB::MiqSqlite3.new(path)
      begin
        yield db, MiqSqlite3DB::MiqSqlite3Page.getPage(db, root)
      ensure
        db.close
      end
    end
  end

  it "retains the complete key of an overflowing index entry" do
    value = "abcdefgh" * 500
    with_index([value]) do |_db, page|
      keys = page.enum_for(:each_cell).map(&:key)
      expect(keys.size).to eq(1)
      expect(keys.first).to end_with(value)
    end
  end

  it "walks an interior index page without reading overflow pages until a key is requested" do
    value = "abcdefgh" * 500
    with_index(Array.new(24, value)) do |db, page|
      expect(page.leaf).to be(false)
      allow(db).to receive(:readPage).and_call_original
      children = page.enum_for(:each_child).to_a
      expect(children.size).to be > 1
      expect(db).not_to have_received(:readPage)

      cell = page.enum_for(:each_cell).first
      key = cell.key
      expect(key).to include(value)
      expect(db).to have_received(:readPage).exactly(8).times
      expect(cell.key).to equal(key)
      expect(db).to have_received(:readPage).exactly(8).times
    end
  end
end
