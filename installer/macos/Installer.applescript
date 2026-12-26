on run
  display dialog "Install Still Exporter for your user account? Existing copies will be backed up before replacement.\n\nRestart DaVinci Resolve after installation." with title "Still Exporter Installer" buttons {"Cancel", "Install"} default button "Install" cancel button "Cancel"
  set resourceDirectory to (POSIX path of (path to me)) & "Contents/Resources/"
  set userDirectory to POSIX path of (path to home folder)
  try
    set resultText to do shell script "/bin/sh " & quoted form of (resourceDirectory & "install.sh") & " " & quoted form of userDirectory
    display dialog resultText with title "Installation Complete" buttons {"OK"} default button "OK"
  on error errorText number errorNumber
    if errorNumber is not -128 then
      display dialog "Installation failed.\n\n" & errorText with title "Still Exporter Installer" buttons {"OK"} default button "OK" with icon stop
    end if
  end try
end run
