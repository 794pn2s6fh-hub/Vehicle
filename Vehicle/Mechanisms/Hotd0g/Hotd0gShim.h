//
//  Hotd0gShim.h
//  hotd0g
//
//  Created by Simon Münch on 7/24/26.
//

/*
     hotd0g - A sandbox escape for iOS 15.0 - 27.3 (RC).
     Copyright (C) 2026 Simon Münch (lostfnm)

     This program is free software: you can redistribute it and/or modify
     it under the terms of the GNU General Public License as published by
     the Free Software Foundation, either version 3 of the License, or
     (at your option) any later version.

     This program is distributed in the hope that it will be useful,
     but WITHOUT ANY WARRANTY; without even the implied warranty of
     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
     GNU General Public License for more details.

     You should have received a copy of the GNU General Public License
     along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/

#ifndef Hotd0gShim_h
#define Hotd0gShim_h

#import <Foundation/Foundation.h>

#ifndef HD_SWIFT_NONISOLATED
#define HD_SWIFT_NONISOLATED __attribute__((swift_attr("nonisolated")))
#endif

void hd_set_logger(void (^log)(NSString *line));

void hd_set_carrier_bookmark(NSData * _Nullable bookmark);

HD_SWIFT_NONISOLATED NSDictionary *hd_connect(void);
HD_SWIFT_NONISOLATED NSDictionary *hd_probe_connection(void); // lightweight launch-only endpoint probe
NSDictionary *hd_grant(NSString *path);         // original path-bookmark grant
HD_SWIFT_NONISOLATED NSDictionary *hd_grant_path(NSString *path); // Facet-style Library/fid grant
HD_SWIFT_NONISOLATED void hd_set_log_suppressed(BOOL suppressed);

HD_SWIFT_NONISOLATED NSDictionary *hd_status(NSString *path);
HD_SWIFT_NONISOLATED NSDictionary *hd_list(NSString *path);
HD_SWIFT_NONISOLATED NSDictionary *hd_read(NSString *path, unsigned long long offset, unsigned long long maxBytes);
HD_SWIFT_NONISOLATED NSDictionary *hd_write(NSString *path, NSData *data);
HD_SWIFT_NONISOLATED NSDictionary *hd_remove(NSString *path);
HD_SWIFT_NONISOLATED NSDictionary *hd_mkdir(NSString *path);
HD_SWIFT_NONISOLATED NSArray<NSString *> *hd_search_inodes(NSString *substr);

NSDictionary *hd_identity(void);

NSDictionary *hd_inode_sweep(unsigned long long maxInodes, double seconds);

HD_SWIFT_NONISOLATED NSDictionary *hd_fid_grant(NSString *path);     // LocalStorage route, fid=<inode>
HD_SWIFT_NONISOLATED NSDictionary *hd_photos_grant(NSString *path);  // PhotosFileProvider route, relative traversal

/// Reads the user-immutable flag for a tone file after granting its parent directory.
HD_SWIFT_NONISOLATED
NSDictionary *hd_file_flags(NSString *path);

/// Sets or clears only UF_IMMUTABLE and verifies the resulting file flags.
HD_SWIFT_NONISOLATED
NSDictionary *hd_set_file_locked(NSString *path, BOOL locked);

/// Reads a whole file after granting access to its parent directory.
HD_SWIFT_NONISOLATED
NSDictionary *hd_read_file(NSString *path);

/// Replaces an existing file in place. The caller can use hd_create_file_exclusive
/// as a fallback when the target leaf does not exist yet.
HD_SWIFT_NONISOLATED
NSDictionary *hd_write_file(NSString *path, NSData *data);

/// Creates a file without replacing an existing leaf.
HD_SWIFT_NONISOLATED
NSDictionary *hd_create_file_exclusive(NSString *path, NSData *data);

/// Removes a leaf after granting its parent directory through the same writer route.
HD_SWIFT_NONISOLATED
NSDictionary *hd_remove_file(NSString *path);

#endif /* Hotd0gShim_h */
