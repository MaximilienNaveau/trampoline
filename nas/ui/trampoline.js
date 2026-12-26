// The window DSM opens for "Trampoline" in its menu (see `config`): just
// index.html in a frame. A window rather than a link to the page
// ("type": "url"), which DSM refuses to open through QuickConnect.
// `Ext` (the ExtJS library) and `_S` (the session's values) are DSM's.
Ext.define("SYNO.SDS.App.Trampoline.Instance", {
  extend: "SYNO.SDS.AppInstance",
  appWindowName: "SYNO.SDS.App.Trampoline.MainWindow",
  constructor: function () {
    this.callParent(arguments);
  }
});

Ext.define("SYNO.SDS.App.Trampoline.MainWindow", {
  extend: "SYNO.SDS.AppWindow",
  constructor: function (cfg) {
    // After "#", so that the token is in no request and no log.
    var page = "/webman/3rdparty/trampoline/index.html#" + encodeURIComponent(_S("SynoToken") || "");
    this.callParent([Ext.apply({
      width: 640,
      height: 560,
      minWidth: 360,
      minHeight: 320,
      layout: "fit",
      items: [new Ext.BoxComponent({
        html: '<iframe title="Trampoline" src="' + page + '" style="border:0;width:100%;height:100%;display:block"></iframe>'
      })]
    }, cfg)]);
  }
});
