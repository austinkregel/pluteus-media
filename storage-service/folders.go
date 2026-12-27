package main

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
)

const sentinel = ".pluteus/mount-check"

var errNotServed = errors.New("the folder is not mounted")

func served(library string) ([]string, error) {
	entries, err := os.ReadDir(library)
	if err != nil {
		return nil, err
	}

	names := []string{}
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		folder, err := openFolder(library, entry.Name())
		if errors.Is(err, errNotServed) {
			continue
		}
		if err != nil {
			return nil, err
		}
		folder.Close()
		names = append(names, entry.Name())
	}
	return names, nil
}

func openFolder(library, name string) (*os.Root, error) {
	if filepath.Base(name) != name || !filepath.IsLocal(name) || name == "." {
		return nil, errNotServed
	}

	folder, err := os.OpenRoot(filepath.Join(library, name))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, errNotServed
	}
	if err != nil {
		return nil, err
	}

	mark, err := folder.Stat(sentinel)
	if errors.Is(err, fs.ErrNotExist) || (err == nil && !mark.Mode().IsRegular()) {
		folder.Close()
		return nil, errNotServed
	}
	if err != nil {
		folder.Close()
		return nil, err
	}
	return folder, nil
}
