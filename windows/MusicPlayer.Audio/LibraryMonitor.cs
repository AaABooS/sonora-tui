using System;
using System.IO;

namespace TerminalMusic
{
    public sealed class LibraryMonitor : IDisposable
    {
        private readonly FileSystemWatcher watcher;
        private readonly object gate = new object();
        private long first;
        private long latest;
        private bool pending;

        public LibraryMonitor(string directory)
        {
            watcher = new FileSystemWatcher(directory)
            {
                IncludeSubdirectories = true,
                NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite
            };
            watcher.Created += (_, args) => Changed();
            watcher.Deleted += (_, args) => Changed();
            watcher.Renamed += (_, args) => Changed();
            watcher.Changed += (_, args) => Changed();
            watcher.Error += (_, args) => Changed();
            try { watcher.EnableRaisingEvents = true; }
            catch { watcher.Dispose(); throw; }
        }

        private void Changed()
        {
            lock (gate)
            {
                long time = Environment.TickCount64;
                if (!pending) first = time;
                latest = time;
                pending = true;
            }
        }

        public bool TakeChange()
        {
            lock (gate)
            {
                long time = Environment.TickCount64;
                if (!pending || (time - latest < 450 && time - first < 2500)) return false;
                pending = false;
                return true;
            }
        }

        public void Dispose() => watcher.Dispose();
    }
}