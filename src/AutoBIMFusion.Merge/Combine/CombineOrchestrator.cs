using System.Runtime.Versioning;
using AutoBIMFusion.Common.Helpers;
using AutoBIMFusion.Merge.Diagnostics;
using AutoBIMFusion.Merge.Combine.Layouts;
using Autodesk.AutoCAD.ApplicationServices;
using Serilog.Core;
using Serilog.Events;
using Exception = System.Exception;

namespace AutoBIMFusion.Merge.Combine;

/// <summary>
///     Координирует слияние DWG-файлов: экспортирует первый Paper Space лист,
///     вычисляет границы, вставляет как блок со смещением.
/// </summary>
[SupportedOSPlatform("windows")]
public static class CombineOrchestrator
{
    public static CombineResult MergeSingleFile(string filePath, BlockInserter inserter, Document targetDoc,
        Logger log, string targetSavePath)
    {
        MergeDiagnosticContext diagnosticContext = MergeDiagnostics.CreateFileContext(filePath);
        var fileName = Path.GetFileName(filePath);
        var layoutName = Path.GetFileNameWithoutExtension(filePath);

        if (MergeDiagnostics.IsEnabled())
        {
            MergeDiagnostics.WriteEvent(diagnosticContext, "file.start", new Dictionary<string, object?>
            {
                ["fileName"] = fileName,
                ["layoutName"] = layoutName
            });
        }

        if (!FileUtil.TryValidateDwg(filePath, out _))
        {
            return SkipFile(diagnosticContext, fileName, log, "invalid or missing DWG");
        }

        if (MergeDiagnostics.IsEnabled())
        {
            MergeDiagnostics.WriteEvent(diagnosticContext, "file.validated", new Dictionary<string, object?>
            {
                ["fileName"] = fileName
            });
        }

        try
        {
            return ProcessPreparedDatabase(filePath, fileName, layoutName, inserter, targetDoc, log, targetSavePath, diagnosticContext);
        }
        catch (Exception ex)
        {
            if (MergeDiagnostics.IsEnabled())
            {
                MergeDiagnostics.WriteEvent(diagnosticContext, "file.failed", new Dictionary<string, object?>
                {
                    ["fileName"] = fileName,
                    ["reason"] = ex.Message,
                    ["exceptionType"] = ex.GetType().FullName,
                    ["isSkipped"] = false
                });
            }
            log.Error(ex, "Failed to merge {FileName}", fileName);
            return CombineResult.Fail(fileName, ex.Message, "Ошибка обработки");
        }
    }

    private static CombineResult ProcessPreparedDatabase(string filePath, string fileName, string layoutName,
        BlockInserter inserter, Document targetDoc, Logger log, string targetSavePath,
        MergeDiagnosticContext diagnosticContext)
    {
        using var prepared = ViewportLayoutExporter.PrepareDatabaseForMerge(filePath, fileName, log, diagnosticContext);

        if (prepared == null)
        {
            return SkipFile(diagnosticContext, fileName, log, "no paper-space layouts");
        }

        // Нормализуем source DB до расчета габаритов, как в рабочей ветке TEST.
        BlockBasePointEditor.NormalizeAllBlocksBasePoints(prepared.Db);

        // ComputeModelSpaceBounds: прямой scan сущностей, не зависит от кэша db.Extmin/Extmax.
        var bounds = ExtentsUtils.ComputeModelSpaceBounds(prepared.Db);

        if (!bounds.HasValue)
        {
            return SkipFile(diagnosticContext, fileName, log, "empty model space");
        }

        if (log.IsEnabled(LogEventLevel.Debug))
        {
            log.Debug("{FileName}: source bounds before insert {Bounds}", fileName, ExtentsUtils.FormatExtents(bounds.Value));
        }

        RasterImagePathFixer.CopyImagesToTargetFolder(prepared.Db, targetSavePath, log,
            Path.GetDirectoryName(filePath), $"source:{fileName}");

        var worldBounds = InsertIntoTarget(inserter, targetDoc, prepared, layoutName, bounds.Value, diagnosticContext);

        if (MergeDiagnostics.IsEnabled())
        {
            MergeDiagnostics.WriteEvent(diagnosticContext, "file.done", new Dictionary<string, object?>
            {
                ["fileName"] = fileName,
                ["sourceBounds"] = MergeDiagnostics.FormatExtents(bounds.Value),
                ["worldBounds"] = MergeDiagnostics.FormatExtents(worldBounds),
                ["targetVisualScale"] = prepared.TargetVisualScale,
                ["linearScaleMultiplier"] = prepared.LinearScaleMultiplier
            });
        }

        return CombineResult.Ok(fileName);
    }

    private static Extents3d? InsertIntoTarget(BlockInserter inserter, Document targetDoc,
        PreparedSourceDatabase prepared, string layoutName, Extents3d bounds,
        MergeDiagnosticContext diagnosticContext)
    {
        using (targetDoc.LockDocument())
        {
            return inserter.InsertNativeObjects(
                targetDoc.Database,
                prepared.Db,
                layoutName,
                bounds,
                prepared.TargetVisualScale,
                prepared.LinearScaleMultiplier,
                diagnosticContext);
        }
    }

    private static CombineResult SkipFile(
        MergeDiagnosticContext diagnosticContext,
        string fileName,
        Logger log,
        string reason)
    {
        if (MergeDiagnostics.IsEnabled())
        {
            MergeDiagnostics.WriteEvent(diagnosticContext, "file.failed", new Dictionary<string, object?>
            {
                ["fileName"] = fileName,
                ["reason"] = reason,
                ["isSkipped"] = true
            });
        }
        log.Warning("{FileName}: skipped ({Reason})", fileName, reason);
        return CombineResult.Warn(fileName, reason);
    }
}
