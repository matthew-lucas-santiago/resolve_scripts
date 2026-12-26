on run
  display dialog "Install Still Exporter for Resolve Free?\n\nOne Scripts menu entry opens a Fusion dialog with both capture modes. A video clip must be open on Fusion. Old Still Exporter menu scripts, including the Python launcher, will be backed up and replaced with this single entry." with title "Still Exporter Installer" buttons {"Cancel", "Install"} default button "Install" cancel button "Cancel"
  set resourceDirectory to (POSIX path of (path to me)) & "Contents/Resources/"
  set userDirectory to POSIX path of (path to home folder)
  try
    set resultText to do shell script "/bin/sh " & quoted form of (resourceDirectory & "install-free.sh") & " " & quoted form of userDirectory
    display dialog resultText with title "Installation Complete" buttons {"OK"} default button "OK"
  on error errorText number errorNumber
    if errorNumber is not -128 then
      display dialog "Installation failed.\n\n" & errorText with title "Still Exporter Installer" buttons {"OK"} default button "OK" with icon stop
    end if
  end try
end run
