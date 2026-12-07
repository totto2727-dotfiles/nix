{
  enable = true;
  ignores = [
    "**/.totto/"
    "**/.DS_Store"
    "tmp/"
    "**/*.local*"
    "!**/*.local.template*"
  ];
  settings = {
    user = {
      name = "totto2727";
      email = "kaihatu.totto2727@gmail.com";
      signingKey = "BA662CD23E2B4AD8";
    };
    commit = {
      gpgsign = true;
    };
    pull = {
      rebase = true;
      autostash = true;
    };
    core = {
      ignorecase = false;
    };
    init = {
      defaultBranch = "main";
    };
    merge = {
      conflictstyle = "zdiff3";
      tool = "vimdiff";
      algorithm = "histogram";
    };
    url."https://github.com/".insteadOf = [
      "git@github.com:"
      "git://github.com/"
    ];
  };
  includes = [
    {
      path = "~/.gitconfig";
    }
    {
      condition = "gitdir:~/work/**/*";
      path = "~/.gitconfig-work";
    }
  ];
}
