///|
test "ext4: sparse covers holes at either end, but not preallocated blocks" {
  let img = ex_image_with_stale_block().unwrap()
  let sb = ex_sb()
  let full = ex_inode(4000L, 0x8001L)
  let written = ex_inode(4096L, 1L)
  assert_eq(@ext4.inode_usage(img, sb, full), (4096L, false))
  assert_eq(@ext4.inode_usage(img, sb, written), (4096L, false))
  assert_eq(@ext4.inode_usage(img, sb, ex_inode(4097L, 1L)), (4096L, true))
  // The only allocated block is beyond EOF. allocated == size, but block 0 is a hole.
  let root = written.block.to_fixedarray()
  root[12] = b'\x01'
  let past = { ..written, block: Bytes::from_array(root), }
  assert_eq(@ext4.inode_usage(img, sb, past), (4096L, true))
}

///|
test "ext4: bounded preview never reads the unmapped next block" {
  let img = ex_image_with_stale_block().unwrap()
  let sb = ex_sb()
  let inode = ex_inode(8192L, 2L)
  assert_eq(@ext4.read_inode_prefix(img, sb, inode, 3L), b"ZZZ")
  assert_eq(@ext4.read_inode_prefix(img, sb, inode, 0L), b"")
  let huge = { ..inode, size: 0x100000001L, }
  assert_eq(@ext4.read_inode_prefix(img, sb, huge, 8L), b"ZZZZZZZZ")
  let large = Ok(@ext4.read_inode_data(img, sb, huge)) catch { err => Err(err) }
  assert_true(large is Err(UnsupportedFeature(_)))
  let missing = Ok(@ext4.read_inode_data(img, sb, inode)) catch {
    err => Err(err)
  }
  assert_true(missing is Err(Io(_)))
}

///|
test "ext4: encrypted metadata is identifiable and data stays unreadable" {
  let inode = { ..ex_inode(4096L, 1L), flags: 0x80800L, }
  assert_true(inode.is_encrypted())
  let check = Ok(@ext4.check_readable_inode(inode)) catch { err => Err(err) }
  assert_true(check is Err(UnsupportedFeature(_)))
  let img = ex_image_with_stale_block().unwrap()
  let head = Ok(@ext4.read_inode_prefix(img, ex_sb(), inode, 8L)) catch {
    err => Err(err)
  }
  assert_true(head is Err(UnsupportedFeature(_)))
}
